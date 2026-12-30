// Covers features/labeling/when-saving-fails.feature.
import GRDB
import Testing
import ChidoriDomain
import ChidoriServices
import TestSupport
@testable import ChidoriPersistence

/// The changes of the user's own work.
enum OwnChange: String, CaseIterable, Sendable {
    case label, rating, addKeyword, removeKeyword, renameKeyword, moveKeyword, deleteKeyword, undo, folderLabel

    /// The table that the change begins with.
    var table: String {
        switch self {
        case .label, .rating, .addKeyword, .removeKeyword, .undo: "media_items"
        case .renameKeyword, .moveKeyword, .deleteKeyword: "keywords"
        case .folderLabel: "folders"
        }
    }

    /// Makes the change in a catalog that `prepare` has seen.
    func make(in catalog: CatalogDatabase, after earlier: ColorLabelChange, to photos: [MediaItem]) throws {
        switch self {
        case .label: _ = try catalog.setMediaItemColorLabels(photos, label: .blue)
        case .rating: _ = try catalog.setMediaItemRatings(photos, rating: Rating(stored: 4)!)
        case .addKeyword: _ = try catalog.addKeywords([.existing(2)], moving: [], to: photos)
        case .removeKeyword: _ = try catalog.removeKeyword(1, from: photos)
        case .renameKeyword: _ = try catalog.renameKeyword(1, to: KeywordName("Roma"))
        case .moveKeyword: _ = try catalog.moveKeyword(1, into: 2)
        case .deleteKeyword: _ = try catalog.deleteKeyword(1)
        case .undo: _ = try catalog.undo(.colorLabels(earlier))
        case .folderLabel: _ = try catalog.setFolderColorLabel(folderID: 1, label: .green)
        }
    }

    /// Gives both photos a red label and the first keyword.
    static func prepare(_ catalog: CatalogDatabase) throws -> ColorLabelChange {
        try catalog.write { db in
            try db.execute(sql: """
                INSERT INTO keywords (id, name, canonical_name) VALUES (1, 'Rome', 'rome'), (2, 'Italy', 'italy')
                """)
        }
        let photos = try catalog.mediaItems(ids: [1, 2])
        _ = try catalog.addKeywords([.existing(1)], moving: [], to: photos)
        return try catalog.setMediaItemColorLabels(photos, label: .red).change
    }
}

/// Everything that the user has added to photos and folders.
func ownWork(_ catalog: CatalogDatabase) throws -> [String] {
    try catalog.read { db in
        try OwnWork.queries.flatMap { try Row.fetchAll(db, sql: $0).map(\.description) }
    }
}

@Test(arguments: OwnChange.allCases)
func aFullDiskIsNamedAndTheChangeWorksOnceThereIsSpace(change: OwnChange) throws {
    let folder = try CatalogFolder(itemCount: 3)
    let catalog = folder.catalog
    let earlier = try OwnChange.prepare(catalog)
    let photos = try catalog.mediaItems(ids: [1, 2])
    let before = try ownWork(catalog)
    try catalog.write { try $0.execute(sql: FullMac.begin) }

    #expect(throws: CatalogError.macFull) { try change.make(in: catalog, after: earlier, to: photos) }
    #expect(try ownWork(catalog) == before)

    try catalog.write { try $0.execute(sql: FullMac.end) }
    try change.make(in: catalog, after: earlier, to: photos)
    #expect(try ownWork(catalog) != before)
}

/// As far as SQLite says, each of these can have other reasons than a full disk.
@Test(arguments: [
    ResultCode.SQLITE_BUSY, .SQLITE_READONLY, .SQLITE_IOERR, .SQLITE_IOERR_WRITE, .SQLITE_IOERR_SHMSIZE,
    .SQLITE_CANTOPEN, .SQLITE_CONSTRAINT_TRIGGER, .SQLITE_ERROR,
])
func nothingElseIsTakenForAFullDisk(code: ResultCode) {
    #expect(CatalogDatabase.catalogError(for: DatabaseError(resultCode: code), in: "test") == .storageFailure)
}

private struct SomeError: Error {
    let path = "/nas/photos/beach.jpg"
}

/// The log is no place for paths, names and keywords.
@Test func theLogHasOnlyTheActionAndTheCode() {
    let error = DatabaseError(
        resultCode: .SQLITE_IOERR_WRITE, message: "secret", sql: "UPDATE keywords SET name = ?", arguments: ["Rome"])
    #expect(CatalogDatabase.logLine(for: error, in: "rename") == "rename failed: SQLite 778")
    #expect(CatalogDatabase.logLine(for: SomeError(), in: "rename") == "rename failed: SomeError")
    // A refusal is no failure of the catalog.
    #expect(CatalogDatabase.logLine(for: CatalogError.keywordNotFound(1), in: "rename") == nil)
}
