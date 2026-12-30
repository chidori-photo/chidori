import Foundation
import GRDB
import Testing
import TestSupport
@testable import ChidoriPersistence

/// A folder with a real catalog that holds `itemCount` photos.
final class CatalogFolder {
    let url: URL
    let catalog: CatalogDatabase
    var catalogURL: URL { url.appendingPathComponent("catalog.sqlite") }
    var copyURL: URL { url.appendingPathComponent("copies/copy.sqlite") }

    init(itemCount: Int = 10) throws {
        url = FileManager.default.temporaryDirectory
            .appendingPathComponent("chidori-catalog-copy-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(
            at: url.appendingPathComponent("copies"), withIntermediateDirectories: true
        )
        catalog = try CatalogDatabase(path: url.appendingPathComponent("catalog.sqlite").path)
        try catalog.write { db in
            try insertVolume(db)
            try insertRootFolder(db)
            for number in 1...itemCount {
                try insertMediaItem(db, displayName: "\(number).jpg", canonicalName: "\(number).jpg")
            }
        }
    }

    deinit { try? FileManager.default.removeItem(at: url) }

    /// Overwrites where a table begins in the file, so that SQLite can't read it anymore.
    ///
    /// - Returns: What `repair` needs.
    @discardableResult
    func damage(_ table: String) throws -> OverwrittenPage {
        let (page, size) = try catalog.read { db in
            (try #require(try UInt64.fetchOne(db, sql: "SELECT rootpage FROM sqlite_schema WHERE name = ?", arguments: [table])),
             try #require(try UInt64.fetchOne(db, sql: "PRAGMA page_size")))
        }
        // Moves everything into the catalog file itself.
        try catalog.dbQueue.writeWithoutTransaction { _ = try $0.checkpoint(.truncate) }
        let damage = try OverwrittenPage(page, ofSize: size, inFileAtPath: catalogURL.path)
        try forgetReadPages()
        return damage
    }

    /// Ends the damage, so that everything can be read again.
    func repair(_ damage: OverwrittenPage) throws {
        try damage.repair()
        try forgetReadPages()
    }

    /// After a change by another connection, the open ones read everything from the file again.
    private func forgetReadPages() throws {
        try DatabaseQueue(path: catalogURL.path).write {
            try $0.execute(sql: "CREATE TABLE IF NOT EXISTS test_change (id); INSERT INTO test_change VALUES (1)")
        }
    }
}
