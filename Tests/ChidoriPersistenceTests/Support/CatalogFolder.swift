import Foundation
import GRDB
import Testing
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

    /// Overwrites where a table begins in the file. Open connections may still know what was
    /// there.
    func damage(_ table: String) throws {
        let (page, size) = try catalog.read { db in
            (try #require(try UInt64.fetchOne(db, sql: "SELECT rootpage FROM sqlite_schema WHERE name = ?", arguments: [table])),
             try #require(try UInt64.fetchOne(db, sql: "PRAGMA page_size")))
        }
        // Moves everything into the catalog file itself.
        try catalog.dbQueue.writeWithoutTransaction { _ = try $0.checkpoint(.truncate) }
        let file = try FileHandle(forUpdating: catalogURL)
        try file.seek(toOffset: (page - 1) * size)
        try file.write(contentsOf: Data(repeating: 0xAB, count: Int(size)))
        try file.close()
    }
}
