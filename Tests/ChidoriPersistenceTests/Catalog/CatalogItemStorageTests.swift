// Covers features/catalog/catalog-schema.feature, and what changing the case of
// a folder's name costs in features/indexing/name-conflicts.feature.
import Foundation
import GRDB
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriPersistence

/// A catalog with the photo `Library/Trip/a.jpg`, added like the app does it.
private func makeLibraryWithPhoto() throws -> (catalog: CatalogDatabase, trip: Folder) {
    let catalog = try makeDatabase()
    let identity = try #require(VolumeIdentity(networkServer: "nas.local", share: "photos"))
    let root = try catalog.addRootFolder(
        AddRootFolderCommand(volumeIdentity: identity, rootPath: try RelativePath("Library"))
    )
    let trip = try catalog.upsertFolder(
        volumeID: root.volumeID,
        parentID: root.id,
        path: try RelativePath("Library/Trip"),
        indexState: .notIndexed
    )
    try catalog.upsertMediaItems([
        MediaItemDraft(
            volumeID: root.volumeID,
            folderID: trip.id,
            kind: .photo,
            path: try RelativePath("Library/Trip/a.jpg"),
            metadata: .photo(try PhotoMetadata(captureDate: 5, width: 10, height: 20)),
            fileSize: 100,
            modifiedAt: 1_000,
            dateAdded: 2_000
        ),
    ])
    return (catalog, trip)
}

/// One such row would make its whole folder unreadable, so SQLite refuses it.
@Test(arguments: [
    "duration_ms = 5",
    "codec = 'h264'",
    "kind = 'video', orientation = 6",
    "kind = 'unsupported', width = NULL, height = NULL",
    "kind = 'unsupported', capture_date = NULL, height = NULL",
    "kind = 'unsupported', capture_date = NULL, width = NULL",
    "kind = 'unsupported', capture_date = NULL, width = NULL, height = NULL, orientation = 6",
    "kind = 'unsupported', capture_date = NULL, width = NULL, height = NULL, duration_ms = 5",
    "kind = 'unsupported', capture_date = NULL, width = NULL, height = NULL, codec = 'h264'",
])
func itemRefusesDetailsThatDoNotFitItsKind(change: String) throws {
    let (catalog, trip) = try makeLibraryWithPhoto()
    #expect(throws: DatabaseError.self) {
        try catalog.write { try $0.execute(sql: "UPDATE media_items SET \(change)") }
    }
    #expect(try catalog.mediaItems(inFolder: trip.id).count == 1)
}

@Test(arguments: [
    "orientation = 6",
    "kind = 'video', duration_ms = 5, codec = 'h264'",
    "kind = 'unsupported', capture_date = NULL, width = NULL, height = NULL",
])
func itemAcceptsDetailsThatFitItsKind(change: String) throws {
    let (catalog, trip) = try makeLibraryWithPhoto()
    try catalog.write { try $0.execute(sql: "UPDATE media_items SET \(change)") }
    #expect(try catalog.mediaItems(inFolder: trip.id).count == 1)
}

@Test func quickHashIsStoredAsExactly32Bytes() throws {
    let (catalog, trip) = try makeLibraryWithPhoto()
    let text = String(repeating: "0a", count: 32)
    for value in ["'\(text)'", "'\(text.prefix(32))'", "x''", "zeroblob(31)", "zeroblob(33)"] {
        #expect(throws: DatabaseError.self, "\(value)") {
            try catalog.write { try $0.execute(sql: "UPDATE media_items SET quick_hash = \(value)") }
        }
    }

    try catalog.write { try $0.execute(sql: "UPDATE media_items SET quick_hash = x'\(text)'") }

    let item = try #require(try catalog.mediaItems(inFolder: trip.id).first)
    #expect(item.contentFingerprint == (try ContentFingerprint(fileSize: 100, sha256: text)))
}

/// A folder can hold thousands of photos in its subfolders. Their paths come
/// from their folders, so a new spelling must not write any of them.
@Test func newFolderSpellingChangesNoItemRow() throws {
    let (catalog, trip) = try makeLibraryWithPhoto()
    try catalog.write { db in
        try db.execute(sql: """
            CREATE TRIGGER refuse_item_updates BEFORE UPDATE ON media_items
            BEGIN
                SELECT RAISE(ABORT, 'an item was changed');
            END
            """)
    }

    let respelled = try catalog.upsertFolder(
        volumeID: trip.volumeID,
        parentID: trip.parentID,
        path: try RelativePath("Library/TRIP"),
        indexState: .notIndexed
    )

    #expect(respelled.id == trip.id)
    let item = try #require(try catalog.mediaItems(inFolder: trip.id).first)
    #expect(item.path.displayPath == "Library/TRIP/a.jpg")
}

/// Before SQLite deletes a folder, a photo or a keyword, it looks for rows that still
/// refer to it, with queries like these. Without an index, each one reads a whole table.
@Test(arguments: [
    ("folders", ["folders", "media_items", "index_job_folders"]),
    ("media_items", ["media_item_keywords"]),
    ("keywords", ["keywords", "media_item_keywords"]),
] as [(String, Set<String>)])
func deletingARowFindsWhatRefersToItThroughIndexes(target: String, referring: Set<String>) throws {
    let catalog = try makeDatabase()
    try catalog.read { db in
        let tables = try String.fetchAll(db, sql: """
            SELECT name FROM sqlite_master WHERE type = 'table' AND name NOT LIKE 'sqlite_%'
            """)
        var checked: Set<String> = []
        for table in tables {
            // One row for each column of each foreign key; `id` numbers the keys.
            let columns = try Row.fetchAll(db, sql: "PRAGMA foreign_key_list(\(table))")
                .filter { $0["table"] == target }
            for (_, key) in Dictionary(grouping: columns, by: { $0["id"] as Int }) {
                let condition = key.map { "\($0["from"] as String) = 1" }.joined(separator: " AND ")
                let plan = try queryPlan(db, "SELECT 1 FROM \(table) WHERE \(condition)")
                #expect(plan.allSatisfy { $0.hasPrefix("SEARCH") }, "\(table): \(plan)")
                checked.insert(table)
            }
        }
        #expect(checked == referring)
    }
}
