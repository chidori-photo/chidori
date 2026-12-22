// Covers features/browsing/sort-order.feature.
import Foundation
import GRDB
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriPersistence

@Test func applyRandomKeysRollsBackAfterAPartialFailure() throws {
    let catalog = try CatalogDatabase(path: ":memory:")
    let identity = try #require(VolumeIdentity(networkServer: "nas.local", share: "photos"))
    let root = try catalog.addRootFolder(
        AddRootFolderCommand(volumeIdentity: identity, rootPath: try RelativePath("Library"))
    )
    let folder = try catalog.upsertFolder(
        volumeID: root.volumeID,
        parentID: root.id,
        path: try RelativePath("Library/Sort"),
        indexState: .indexed
    )
    let draft: (String, Int64, Int64) throws -> MediaItemDraft = { name, key, dateAdded in
        try MediaItemDraft(
            volumeID: root.volumeID,
            folderID: folder.id,
            kind: .photo,
            path: try RelativePath("Library/Sort/\(name)"),
            randomKey: try #require(RandomKey(key)),
            metadata: .photo(try PhotoMetadata(captureDate: 1)),
            fileSize: 100,
            modifiedAt: 1_000,
            dateAdded: dateAdded
        )
    }
    try catalog.upsertMediaItems([
        try draft("a.jpg", 1, 1),
        try draft("b.jpg", 2, 2),
    ])
    let items = try catalog.mediaItems(inFolder: folder.id)
    let ids = items.map(\.id)
    let before = items.map(\.randomKey)

    // A trigger fails the second update, after the first update has run
    // inside the transaction; the whole reshuffle must roll back.
    try catalog.write { db in
        try db.execute(sql: """
            CREATE TRIGGER fail_last_key
            BEFORE UPDATE OF random_key ON media_items
            WHEN NEW.random_key = 9999
            BEGIN
                SELECT RAISE(ABORT, 'forced failure');
            END
            """)
    }
    #expect(throws: CatalogError.storageFailure) {
        try catalog.applyRandomKeys(
            folderID: folder.id,
            assignments: [
                RandomKeyAssignment(itemID: ids[0], randomKey: try #require(RandomKey(100))),
                RandomKeyAssignment(itemID: ids[1], randomKey: try #require(RandomKey(9999))),
            ]
        )
    }
    #expect(try catalog.mediaItems(inFolder: folder.id).map(\.randomKey) == before)
}

@Test(arguments: [
    (FolderSortOrder.filename, "idx_media_items_folder_name"),
    (.captureDate, "idx_media_items_folder_capture_date"),
    (.dateAdded, "idx_media_items_folder_date_added"),
    (.random, "idx_media_items_folder_random_key"),
])
func sortingAFolderReadsOnlyItsIndex(order: FolderSortOrder, index: String) throws {
    let catalog = try makeDatabase()
    let plan = try catalog.read { db in
        try queryPlan(db, CatalogDatabase.mediaItemIDsSQL(sortedBy: order), arguments: [1])
    }
    // One step means no temporary sort either.
    #expect(plan == ["SEARCH media_items USING COVERING INDEX \(index) (folder_id=?)"])
}
