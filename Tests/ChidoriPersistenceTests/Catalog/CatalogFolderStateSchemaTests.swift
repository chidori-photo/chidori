// Covers features/catalog/catalog-schema.feature.
import Foundation
import GRDB
import Testing
import ChidoriDomain
@testable import ChidoriPersistence

private func makeLibrary() throws -> CatalogDatabase {
    let database = try makeDatabase()
    try database.write { db in
        try insertVolume(db)
        try insertRootFolder(db)
        try db.execute(sql: """
            INSERT INTO folders
                (volume_id, parent_id, display_name, display_path, canonical_key)
            VALUES (1, 1, 'A', 'Library/A', 'library/a')
            """)
    }
    return database
}

@Test(arguments: [
    "failure = 'unreadable', index_state = 'notIndexed'",
    "failure = 'permissionDenied', index_state = 'stale'",
    "failure = 'timedOut', index_state = 'stale'",
    "is_missing = 1, index_state = 'notIndexed'",
    "is_missing = 1, index_state = 'stale'",
    "subfolders_known = 1, other_name = 'a', last_checked_at = 5",
    "is_chosen = 1",
])
func folderAcceptsFactsThatFitItsState(change: String) throws {
    let database = try makeLibrary()
    try database.write { db in
        try db.execute(sql: "UPDATE folders SET \(change) WHERE id = 2")
    }
    #expect(try database.folder(id: 2) != nil)
}

@Test(arguments: [
    "failure = 'broken'",
    "failure = 'unreadable', index_state = 'indexing'",
    "failure = 'unreadable', index_state = 'indexed'",
    "is_missing = 2",
    "is_missing = 1, index_state = 'indexing'",
    "is_missing = 1, index_state = 'indexed'",
    "subfolders_known = 2",
    "is_chosen = 2",
    "other_name = ''",
])
func folderRefusesFactsThatContradictItsState(change: String) throws {
    let database = try makeLibrary()
    #expect(throws: DatabaseError.self) {
        try database.write { db in
            try db.execute(sql: "UPDATE folders SET \(change) WHERE id = 2")
        }
    }
}

@Test func rootFolderCannotBeMissing() throws {
    let database = try makeLibrary()
    // The table's check is meant, not the trigger about what is still present in the folder.
    try database.write { try $0.execute(sql: "DROP TRIGGER prevent_missing_folder_with_present_contents") }
    #expect(throws: DatabaseError.self) {
        try database.write { db in
            try db.execute(sql: "UPDATE folders SET is_missing = 1 WHERE id = 1")
        }
    }
}

/// The table's own checks refuse these, so turn them off.
@Test(arguments: [
    "UPDATE folders SET failure = 'unreadable', index_state = 'indexing' WHERE id = 2",
    "UPDATE folders SET failure = 'unreadable', index_state = 'indexed', last_checked_at = 5 WHERE id = 2",
    "UPDATE folders SET is_missing = 1, index_state = 'indexing' WHERE id = 2",
    "UPDATE folders SET is_missing = 1, index_state = 'indexed', last_checked_at = 5 WHERE id = 2",
    // An indexed folder that was never checked is only read as stale if nothing else is wrong.
    "UPDATE folders SET failure = 'unreadable', index_state = 'indexed' WHERE id = 2",
    "UPDATE folders SET is_missing = 1, index_state = 'indexed' WHERE id = 2",
    "UPDATE folders SET is_missing = 1 WHERE id = 1",
    "UPDATE folders SET parent_id = 2 WHERE id = 2",
    "DELETE FROM folders WHERE id = 2; UPDATE folders SET id = 3",
])
func foldersReadRejectsFactsThatContradictEachOther(damage: String) throws {
    let database = try makeLibrary()
    try database.write { db in
        try db.execute(sql: "PRAGMA ignore_check_constraints = ON")
        try db.execute(sql: "DROP TRIGGER prevent_missing_folder_with_present_contents")
        try db.execute(sql: damage)
        try db.execute(sql: "PRAGMA ignore_check_constraints = OFF")
    }
    #expect(throws: CatalogError.invalidStoredData) {
        _ = try database.folders()
    }
}

/// No check refuses this, so the library must stay readable.
@Test func indexedFolderThatWasNeverCheckedIsIndexedAgain() throws {
    let database = try makeLibrary()
    try database.write { db in
        try db.execute(sql: """
            UPDATE folders SET index_state = 'indexed', last_checked_at = 5;
            UPDATE folders SET last_checked_at = NULL, is_chosen = 1, color_label = 'red' WHERE id = 2;
            """)
    }
    #expect(try database.folders().map(\.indexState) == [.indexed, .stale])
    #expect(try database.folder(id: 2)?.colorLabel == .red)
    // The counts agree with the folders.
    #expect(try database.folderIndexStateCounts() == [.indexed: 1, .stale: 1])
    #expect(try database.chosenFolderIndexStateCounts() == [.stale: 1])

    #expect(try database.automaticIndexScope() == .folders([2]))
    #expect(try database.queueAutomaticIndexJob() != nil)
    #expect(try database.folder(id: 2)?.indexState == .indexing)
}

/// The user may also choose it.
@Test func indexedFolderThatWasNeverCheckedCanBeQueued() throws {
    let database = try makeLibrary()
    try database.write { try $0.execute(sql: "UPDATE folders SET index_state = 'indexed'") }
    let folders = try database.folders()
    let plan = try IndexScope.everything.planRemaining(rootID: 1, folders: folders)
    #expect(plan.changes.map(\.folderID) == [1, 2])
    _ = try database.applyIndexScopePlan(plan, scope: .everything)
    #expect(try database.folders().map(\.indexState) == [.indexing, .indexing])
}

@Test func storedEmptyProvisionalAndMissingSecondNamesAreCorrectedOnRead() throws {
    let database = try makeLibrary()
    try database.write { db in
        try insertMediaItem(db, folderID: 2)
        try db.execute(sql: """
            UPDATE media_items SET file_size = 0, is_provisional = 1, is_missing = 1,
                other_name = 'img_0001.jpg';
            UPDATE folders SET is_missing = 1, other_name = 'a' WHERE id = 2;
            """)
    }
    let folder = try #require(try database.folder(id: 2))
    #expect(folder.isMissing && folder.otherName == nil)
    let item = try #require(try database.mediaItems(inFolder: 2).first)
    #expect(item.isMissing && item.otherName == nil)
    #expect(item.fileSize == 0 && !item.isProvisional)
}

/// A second name is only shown and compared. So one that doesn't fit is left out, and everything stays readable.
@Test(arguments: ["A", "zzz"])
func storedSecondNameThatDoesNotFitHidesNoFolderOrPhoto(folderName: String) throws {
    let database = try makeLibrary()
    try database.write { db in
        try db.execute(sql: "UPDATE folders SET other_name = ? WHERE id = 2", arguments: [folderName])
        try insertMediaItem(db, folderID: 2)
        try db.execute(
            sql: "UPDATE media_items SET other_name = iif(?, display_name, 'zzz')", arguments: [folderName == "A"])
    }
    #expect(try database.folders().map(\.otherName) == [nil, nil])
    #expect(try database.mediaItems(inFolder: 2).map(\.otherName) == [nil])
    #expect(try database.nameConflicts() == [])
}

/// The folder as it is read has no second name either, so nothing seems to have changed.
@Test func aFolderThatComesBackLeavesItsOldSecondNameBehind() throws {
    let database = try makeLibrary()
    try database.write { db in
        try db.execute(sql: "UPDATE folders SET is_missing = 1, index_state = 'stale', other_name = 'a' WHERE id = 2")
    }
    _ = try database.upsertFolder(
        volumeID: 1, parentID: 1, path: try RelativePath("Library/A"), otherName: nil, foundBy: .other)
    #expect(try database.folder(id: 2)?.isMissing == false)
    #expect(try database.nameConflicts() == [])
}

@Test func storedAutomaticJobForEverythingIsInvalidStoredData() throws {
    let database = try makeLibrary()
    try database.write { db in
        try db.execute(sql: "PRAGMA ignore_check_constraints = ON")
        try db.execute(sql: """
            INSERT INTO index_jobs (scope_kind, status, is_automatic)
            VALUES ('everything', 'queued', 1)
            """)
        try db.execute(sql: "PRAGMA ignore_check_constraints = OFF")
    }
    #expect(throws: CatalogError.invalidStoredData) {
        _ = try database.activeIndexJob()
    }
}

@Test func volumeRemembersItsLastRescan() throws {
    let database = try makeLibrary()
    let time = try database.write { db in
        try db.execute(sql: "UPDATE volumes SET last_rescan_at = 1234")
        return try Int64.fetchOne(db, sql: "SELECT last_rescan_at FROM volumes")
    }
    #expect(time == 1_234)
}

@Test func missingAndPresentItemsCanShareANameButTwoPresentOnesCannot() throws {
    let database = try makeLibrary()
    func markMissing(_ id: Int64) throws {
        try database.write { db in
            try db.execute(sql: "UPDATE media_items SET is_missing = 1 WHERE id = ?", arguments: [id])
        }
    }
    try database.write { try insertMediaItem($0) }
    #expect(throws: DatabaseError.self) {
        try database.write { try insertMediaItem($0) }
    }

    try markMissing(1)
    try database.write { try insertMediaItem($0) }
    let ids = try database.mediaItems(inFolder: 1).map(\.id)
    #expect(ids.count == 2)
    #expect(throws: DatabaseError.self) {
        try database.write { db in
            try db.execute(sql: "UPDATE media_items SET is_missing = 0 WHERE id = 1")
        }
    }
    // Several missing items can share it too.
    try markMissing(try #require(ids.last))
    try database.write { try insertMediaItem($0) }
    #expect(try database.mediaItems(inFolder: 1).filter(\.isMissing).count == 2)
}

private func draft(size: Int64) throws -> MediaItemDraft {
    try MediaItemDraft(
        volumeID: 1,
        folderID: 1,
        kind: .unsupported,
        path: try RelativePath("Library/IMG_0001.JPG"),
        metadata: .unsupported,
        fileSize: size,
        modifiedAt: 2_000,
        dateAdded: 2_000
    )
}

@Test func indexingAPathSharedWithAMissingItemUpdatesThePresentOne() throws {
    let database = try makeLibrary()
    try database.write { db in
        // The missing item is the newer one, so its ID can't decide.
        try insertMediaItem(db)
        try db.execute(sql: "UPDATE media_items SET is_missing = 1")
        try insertMediaItem(db)
        try db.execute(sql: "UPDATE media_items SET is_missing = 1 WHERE id = 2")
        try db.execute(sql: "UPDATE media_items SET is_missing = 0 WHERE id = 1")
    }

    try database.upsertMediaItems([draft(size: 777)])

    let items = try database.mediaItems(inFolder: 1)
    #expect(items.map(\.isMissing) == [false, true])
    #expect(items.map(\.fileSize) == [777, 1_234])
}

@Test func newFileAtThePathOfAMissingItemGetsItsOwnItem() throws {
    let database = try makeLibrary()
    try database.write { db in
        try insertMediaItem(db)
        try db.execute(sql: "UPDATE media_items SET is_missing = 1")
    }

    try database.upsertMediaItems([draft(size: 777)])

    let items = try database.mediaItems(inFolder: 1)
    #expect(items.map(\.id) == [1, 2])
    #expect(items.map(\.isMissing) == [true, false])
    #expect(items.map(\.fileSize) == [1_234, 777])
}

@Test func itemLookupsByNameAndSizeUseAnIndex() throws {
    let database = try makeLibrary()
    try database.read { db in
        let byName = try queryPlan(
            db,
            CatalogDatabase.itemsByNameSQL(nameCount: 2),
            arguments: [1, "a", "b"]
        )
        #expect(byName.first?.hasSuffix(
            "INDEX idx_media_items_folder_name (folder_id=? AND canonical_name=?)"
        ) == true, "\(byName)")
        // Nothing looks for a size yet; matching moves will (#109).
        let bySize = try queryPlan(db, "SELECT id FROM media_items WHERE file_size = 5")
        #expect(bySize == [
            "SEARCH media_items USING COVERING INDEX idx_media_items_file_size (file_size=?)",
        ])
    }
}

/// The connection check reads one file while the NAS may be failing, so finding
/// one mustn't read the whole library.
@Test(arguments: [
    (true, ["[2]", "[5, 9]", 1, 1], "SEARCH media_items USING INTEGER PRIMARY KEY (rowid=?)"),
    (false, ["[2]", 5, 9, 1, 1], "SEARCH media_items USING INTEGER PRIMARY KEY (rowid>? AND rowid<?)"),
] as [(Bool, StatementArguments, String)])
func connectionCheckFindsAFileByItsID(amongIDs: Bool, arguments: StatementArguments, search: String) throws {
    let database = try makeLibrary()
    let plan = try database.read { db in
        try queryPlan(db, CatalogDatabase.presentItemPathSQL(amongIDs: amongIDs), arguments: arguments)
    }
    #expect(plan.filter { $0.contains("media_items") } == [search])
    // SQLite runs a "correlated" subquery again for every item. The one for the
    // folders to leave out must run once, and only read those folders.
    #expect(!plan.contains { $0.contains("CORRELATED") }, "\(plan)")
    #expect(plan.filter { $0.hasPrefix("SEARCH folders") } == [
        "SEARCH folders USING COVERING INDEX idx_folders_parent (parent_id=?)",
        "SEARCH folders USING INTEGER PRIMARY KEY (rowid=?)",
    ])
    #expect(plan.filter { $0.hasPrefix("SCAN") }.allSatisfy {
        $0 == "SCAN excluded" || $0.hasPrefix("SCAN json_each") || $0.hasPrefix("SCAN tried")
    }, "\(plan)")
    #expect(!plan.contains { $0.contains("TEMP B-TREE") }, "\(plan)")
}

/// Adds items with these IDs to the folder A.
private func addItems(_ ids: some Sequence<Int64>, to database: CatalogDatabase, isMissing: Bool = false) throws {
    try database.write { db in
        for id in ids {
            try insertMediaItem(db, folderID: 2, displayName: "\(id).jpg", canonicalName: "\(id).jpg")
            try db.execute(
                sql: "UPDATE media_items SET id = ?, is_missing = ? WHERE id = ?",
                arguments: [id, isMissing, db.lastInsertedRowID]
            )
        }
    }
}

/// Files in a renamed folder are gone together and have neighboring IDs. If one
/// of them came up most of the time, the three tries of a connection check could
/// all fail although the NAS answers.
@Test func connectionCheckDoesNotFavorTheFileAfterManyUnusableIDs() throws {
    let database = try makeLibrary()
    try addItems(1...50, to: database)
    try addItems(4_001...5_000, to: database, isMissing: true)
    try addItems(9_951...10_000, to: database)

    var random = SplitMix64(seed: 1)
    var counts: [String: Int] = [:]
    for _ in 0..<500 {
        let path = try #require(
            try database.randomPresentItemPath(using: &random, outside: [], notDirectlyIn: nil))
        counts[path.lastComponent, default: 0] += 1
    }

    // Each of the 100 files is due 5 times.
    #expect(counts.count > 80)
    #expect(counts.values.allSatisfy { $0 < 20 }, "\(counts)")
}

@Test(arguments: [1, 500_000, 1_000_000] as [Int64])
func connectionCheckFindsTheOnlyFileAmongAMillionIDs(id: Int64) throws {
    let database = try makeLibrary()
    try addItems([1, 500_000, 1_000_000].filter { $0 != id }, to: database, isMissing: true)
    try addItems([id], to: database)

    var random = SplitMix64(seed: 1)
    for _ in 0..<10 {
        #expect(try database.randomPresentItemPath(using: &random, outside: [], notDirectlyIn: nil)?
            .lastComponent == "\(id).jpg")
    }
}

/// The window reads the pairs whenever it refreshes, so this mustn't read every
/// photo in the library.
@Test func nameConflictsAreFoundThroughAnIndex() throws {
    let database = try makeLibrary()
    let plan = try database.read { try queryPlan($0, CatalogDatabase.nameConflictsSQL) }
    let items = try #require(plan.firstIndex { $0.contains("media_items") })
    #expect(plan[items] == "SCAN media_items USING INDEX idx_media_items_other_name")
    // The folders of those few items are looked up one by one.
    #expect(plan[items + 1] == "SEARCH folders USING INTEGER PRIMARY KEY (rowid=?)", "\(plan)")
}

/// The window counts them whenever it refreshes (#188).
@Test func chosenFoldersAreCountedByStateFromAnIndexAlone() throws {
    let database = try makeLibrary()
    let plan = try database.read { db in
        try queryPlan(db, CatalogDatabase.countFoldersSQL(where: CatalogDatabase.isChosenAndPresent))
    }
    #expect(plan == ["SCAN folders USING COVERING INDEX idx_folders_chosen"])
}

/// chidori looks for new folders whenever a folder is opened.
@Test func foldersWaitingForTheirFirstIndexingAreFoundThroughAnIndex() throws {
    let database = try makeLibrary()
    let plan = try database.read { try queryPlan($0, CatalogDatabase.waitingFoldersSQL) }
    #expect(plan.contains {
        $0 == "SEARCH folders USING INDEX idx_folders_chosen (index_state=? AND last_checked_at=?)"
    }, "\(plan)")
}

/// Each step reads only the photos of a few folders or sizes, among millions.
@Test(arguments: [
    (CatalogDatabase.itemsWithoutFingerprintInFoldersSQL, "idx_media_items_present_name (folder_id=?)"),
    (CatalogDatabase.itemsWithoutFingerprintOfSizesSQL, "idx_media_items_file_size (file_size=?)"),
    (CatalogDatabase.missingSizesToMatchSQL, "idx_media_items_shuffle (folder_id=? AND is_missing=?)"),
])
func photosWithoutFingerprintAreFoundThroughAnIndex(sql: String, index: String) throws {
    let database = try makeLibrary()
    let plan = try database.read { try queryPlan($0, sql, arguments: ["[1]"]) }
    #expect(plan.contains { $0 == "SEARCH media_items USING INDEX " + index }, "\(plan)")
    #expect(!plan.contains { $0.hasPrefix("SCAN media_item") }, "\(plan)")
}

/// An opened folder can have thousands of new sizes. For each, SQLite counts only photos of that
/// size, and it doesn't read the list of all folders again.
@Test func photosWithoutFingerprintAreCountedBySizeThroughAnIndex() throws {
    let database = try makeLibrary()
    let plan = try database.read { db in
        try queryPlan(
            db, CatalogDatabase.sizesOfFewItemsWithoutFingerprintSQL, arguments: ["[1]", "[1]", 2, 1]
        )
    }
    #expect(plan.filter { $0.contains("media_items") } == [
        "SEARCH media_items USING INDEX idx_media_items_file_size (file_size=?)",
    ], "\(plan)")
    #expect(plan.contains { $0.hasPrefix("LIST SUBQUERY") }, "\(plan)")
    #expect(!plan.contains { $0.hasPrefix("CORRELATED LIST") }, "\(plan)")
}

/// Half a million photos can have one size. So each step has to find where the last one ended with
/// `rowid`, too, and not only the size. Only the photos that share theirs are read from the table.
@Test func photosOfSharedSizesAreFoundThroughAnIndexStepByStep() throws {
    let database = try makeLibrary()
    let plan = try database.read { db in
        try queryPlan(db, CatalogDatabase.itemsOfSharedSizesSQL, arguments: [1, 1, 100])
    }
    let index = "USING COVERING INDEX idx_media_items_file_size"
    #expect(plan.contains("SEARCH media_items \(index) (file_size=? AND rowid>?)"), "\(plan)")
    #expect(plan.contains("SEARCH media_items \(index) (file_size>?)"), "\(plan)")
    #expect(plan.contains("SEARCH item USING INTEGER PRIMARY KEY (rowid=?)"), "\(plan)")
    #expect(plan.contains { $0.hasPrefix("SEARCH other") && $0.hasSuffix("\(index) (file_size=?)") }, "\(plan)")
    #expect(!plan.contains { $0.contains("SCAN") && $0 != "SCAN step" || $0.contains("TEMP B-TREE") }, "\(plan)")
}

/// Each scheduled rescan looks for them before anything else.
@Test func annotatedPhotosWithoutFingerprintAreFoundThroughAnIndex() throws {
    let database = try makeLibrary()
    let plan = try database.read { db in
        try queryPlan(db, CatalogDatabase.annotatedItemsWithoutFingerprintSQL, arguments: ["[1]"])
    }
    #expect(plan.contains {
        $0 == "SEARCH media_items USING INDEX idx_media_items_shuffle (folder_id=? AND is_missing=?)"
    }, "\(plan)")
    #expect(plan.contains { $0 == "SEARCH media_item_keywords USING PRIMARY KEY (item_id=?)" }, "\(plan)")
    #expect(!plan.contains { $0.hasPrefix("SCAN media_item") }, "\(plan)")
}

@Test func newFolderSpellingFindsTheFoldersBelowThroughAnIndex() throws {
    let database = try makeLibrary()
    let plan = try database.read { db in
        try queryPlan(db, CatalogDatabase.pathsBelowSQL, arguments: [1])
    }
    #expect(plan.contains { $0.contains("idx_folders_parent") }, "\(plan)")
    #expect(!plan.contains { $0.hasPrefix("SCAN folders") }, "\(plan)")
}
