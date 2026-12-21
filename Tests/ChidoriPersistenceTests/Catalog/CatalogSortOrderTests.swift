import Foundation
import GRDB
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriPersistence

@Test func migratingVersionSixCatalogAddsSortIndexesAndKeepsRows() throws {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("chidori-sort-migration-\(UUID().uuidString).sqlite")
    defer {
        for suffix in ["", "-wal", "-shm"] {
            try? FileManager.default.removeItem(atPath: url.path + suffix)
        }
    }
    do {
        var configuration = Configuration()
        configuration.foreignKeysEnabled = true
        let queue = try DatabaseQueue(path: url.path, configuration: configuration)
        try CatalogDatabase.migrator.migrate(queue, upTo: "v6_color_labels")
        try queue.write { db in
            try insertVolume(db)
            try insertRootFolder(db)
            try insertMediaItem(db)
            try db.execute(
                sql: "UPDATE media_items SET color_label = 'blue' WHERE id = 1"
            )
        }
        try queue.close()
    }

    let migrated = try CatalogDatabase(path: url.path)
    let item = try #require(try migrated.mediaItems(inFolder: 1).first)
    #expect(item.colorLabel == .blue)

    let details: [String] = try migrated.write { db in
        try [
            ("ORDER BY capture_date DESC, canonical_key, id", "idx_media_items_folder_capture_date_id"),
            ("ORDER BY date_added DESC, canonical_key, id", "idx_media_items_folder_date_added_id"),
        ].map { clause, _ in
            let rows = try Row.fetchAll(
                db,
                sql: "EXPLAIN QUERY PLAN SELECT id FROM media_items WHERE folder_id = ? \(clause)",
                arguments: [1]
            )
            return rows.map { $0["detail"] as String }.joined(separator: "|")
        }
    }
    for (index, detail) in details.enumerated() {
        #expect(detail.contains(index == 0
            ? "idx_media_items_folder_capture_date_id"
            : "idx_media_items_folder_date_added_id"))
        #expect(!detail.contains("TEMP B-TREE"))
    }
}

@Test func sortQueryPlansUseCoveringFolderIndexesWithoutTemporarySort() throws {
    let catalog = try CatalogDatabase(path: ":memory:")
    let queries: [(String, String)] = [
        ("ORDER BY canonical_key, id", "idx_media_items_folder_canonical_key_id"),
        ("ORDER BY capture_date DESC, canonical_key, id", "idx_media_items_folder_capture_date_id"),
        ("ORDER BY date_added DESC, canonical_key, id", "idx_media_items_folder_date_added_id"),
        ("ORDER BY random_key, id", "idx_media_items_folder_random_key_id"),
    ]
    for (clause, expectedIndex) in queries {
        let details: [String] = try catalog.write { db in
            let rows = try Row.fetchAll(
                db,
                sql: "EXPLAIN QUERY PLAN SELECT id FROM media_items WHERE folder_id = ? \(clause)",
                arguments: [1]
            )
            return rows.map { $0["detail"] as String }
        }
        #expect(details.contains { $0.contains(expectedIndex) }, "\(clause): \(details)")
        #expect(!details.contains { $0.contains("TEMP B-TREE") }, "\(clause): \(details)")
    }
}
