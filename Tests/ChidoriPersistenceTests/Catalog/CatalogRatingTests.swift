// Covers features/labeling/ratings.feature.
import Foundation
import GRDB
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriPersistence

/// Items 1 to `count` in the root folder.
private func fill(_ catalog: CatalogDatabase, count: Int) throws {
    try catalog.write { db in
        try insertVolume(db)
        try insertRootFolder(db)
        for number in 1...count {
            try insertMediaItem(db, displayName: "\(number).jpg", canonicalName: "\(number).jpg")
        }
    }
}

@Test func ratingsSurviveReopeningTheCatalogAndAreInItsBackup() throws {
    let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("chidori-ratings-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let (path, backup) = (folder.appendingPathComponent("catalog.sqlite").path, folder.appendingPathComponent("copy.sqlite").path)
    // Every rating there is, so that each number means the same when it is read again.
    let ratings = [.rejected, .unrated] + Rating.Stars.allCases.map(Rating.stars)
    do {
        let catalog = try CatalogDatabase(path: path)
        try fill(catalog, count: ratings.count)
        for (item, rating) in zip(try catalog.mediaItems(inFolder: 1), ratings) {
            _ = try catalog.setMediaItemRatings([item], rating: rating)
        }
        _ = try catalog.copyCatalog(toFileAtPath: backup)
    }
    for file in [path, backup] {
        let catalog = try CatalogDatabase(path: file)
        #expect(try catalog.mediaItems(inFolder: 1).map(\.rating) == ratings)
        // Decision 0025: these numbers never change their meaning.
        #expect(try catalog.read { try Int.fetchAll($0, sql: "SELECT rating FROM media_items ORDER BY id") }
            == [-1, 0, 1, 2, 3, 4, 5])
    }
}

@Test(arguments: ["-2", "6", "NULL", "'many'", "2.5"])
func theCatalogRefusesAnythingElseAsARating(value: String) throws {
    let catalog = try makeDatabase()
    try fill(catalog, count: 1)
    let update = "UPDATE media_items SET rating = \(value)"
    #expect(throws: DatabaseError.self) { try catalog.write { try $0.execute(sql: update) } }
    #expect(try catalog.mediaItems(inFolder: 1).map(\.rating) == [.unrated])
}

@Test func aDamagedRatingIsAnError() throws {
    let catalog = try makeDatabase()
    try fill(catalog, count: 1)
    let change = try catalog.setMediaItemRatings(catalog.mediaItems(inFolder: 1), rating: .rejected).change
    try catalog.write { db in
        try db.execute(sql: "PRAGMA ignore_check_constraints = ON")
        try db.execute(sql: "UPDATE media_items SET rating = 6")
        try db.execute(sql: "PRAGMA ignore_check_constraints = OFF")
    }
    #expect(throws: CatalogError.invalidStoredData) { try catalog.mediaItems(inFolder: 1) }
    #expect(throws: CatalogError.invalidStoredData) { try catalog.undo(.ratings(change)) }
}

/// The query plan is the same whether the index has all that `isAnnotatedSQL` asks for or not. So
/// this looks at the program that SQLite runs: which columns does it read from the rows themselves?
@Test func lookingForAnnotatedPhotosDoesNotReadTheRowsOfTheOthers() throws {
    let catalog = try makeDatabase()
    for (sql, expected) in [
        (CatalogDatabase.annotatedItemsWithoutFingerprintSQL, ["quick_hash"]),
        (CatalogDatabase.annotatedItemsWithFingerprintSQL, ["quick_hash"]),
        (CatalogDatabase.missingItemsToFollowSQL, ["quick_hash", "missing_since"]),
    ] {
        let read = try catalog.read { db -> Set<String> in
            let table = try Int.fetchOne(db, sql: "SELECT rootpage FROM sqlite_master WHERE name = 'media_items'")
            let steps = try Row.fetchAll(db, sql: "EXPLAIN \(sql)", arguments: ["[1]"])
            // A cursor is what SQLite reads a table or index with. `p1` is its number.
            let cursors = Set(steps.filter { $0["opcode"] == "OpenRead" && $0["p2"] == table }.map { $0["p1"] as Int })
            #expect(cursors.count == 1)
            let columns = try String.fetchAll(db, sql: "SELECT name FROM pragma_table_info('media_items') ORDER BY cid")
            return Set(steps.filter { $0["opcode"] == "Column" && cursors.contains($0["p1"]) }.map { columns[$0["p2"]] })
        }
        #expect(read == Set(expected), "\(sql)")
    }
}
