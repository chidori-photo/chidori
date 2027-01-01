import Foundation
import GRDB
import ChidoriDomain
import ChidoriServices
import ChidoriPersistence

// Benchmark of a round of matching with nothing to decide (#1166), as in a library that got its first index
// not long ago: of each file size, one new photo has a fingerprint and two have none yet. So all sizes have
// to wait, and every check begins with going through them.
//
// It fails if a photo stops being new, because nothing was compared with the unread ones.

private struct WrongResult: Error {
    let reason: String
}

private let folderCount = 40_000
private let photosOfASize = 3

private func fill(_ path: String, sizeCount: Int) throws {
    let catalog = try CatalogDatabase(path: path)
    guard let identity = VolumeIdentity(networkServer: "server", share: "share") else {
        throw WrongResult(reason: "The volume has no identity.")
    }
    let root = try catalog.addRootFolder(
        AddRootFolderCommand(volumeIdentity: identity, rootPath: RelativePath("library")))
    let queue = try DatabaseQueue(path: path)
    try queue.write { db in
        // Photos of the same size are far from each other in the table, and in different folders.
        try db.execute(sql: """
            WITH RECURSIVE numbers(n) AS (SELECT 2 UNION ALL SELECT n + 1 FROM numbers WHERE n < \(folderCount))
            INSERT INTO folders (id, volume_id, parent_id, display_name, display_path, canonical_key,
                index_state, last_checked_at)
            SELECT n, \(root.volumeID), \(root.id), 'album ' || n, 'library/album ' || n, 'library/album ' || n,
                'indexed', 1
            FROM numbers;

            WITH RECURSIVE numbers(n) AS (
                SELECT 0 UNION ALL SELECT n + 1 FROM numbers WHERE n < \(photosOfASize * sizeCount - 1)
            )
            INSERT INTO media_items (folder_id, kind, display_name, canonical_name, capture_date, width, height,
                file_size, modified_at, date_added, quick_hash, is_provisional)
            SELECT 2 + n % (\(folderCount) - 1), 'photo',
                'img_20190304_' || n || '.jpg', 'img_20190304_' || n || '.jpg', 1100000000000 + n * 1000, 4032, 3024,
                5000000 + n % \(sizeCount), 1100000000000 + n * 1000, 1,
                CASE WHEN n < \(sizeCount) THEN randomblob(32) END, 1
            FROM numbers;
            """)
    }
    try queue.writeWithoutTransaction { _ = try $0.checkpoint(.truncate) }
    try queue.close()
}

func measureBlockedSizes(_ sizeCount: Int, in directory: URL) async throws {
    let path = directory.appendingPathComponent("blocked.sqlite").path
    try fill(path, sizeCount: sizeCount)
    let catalog = try CatalogDatabase(path: path)
    let nas = EmptyNAS()
    let indexer = CatalogIndexer(
        store: catalog, writer: catalog, fileSystem: nas, decoder: nas, connection: nas,
        contentHasher: nas, clock: SystemCatalogClock(), randomSeed: 7,
        eventLog: nil
    )
    print("\n\(sizeCount) file sizes with a new photo, each with \(photosOfASize - 1) unread ones\n")
    print("| A round of matching | Time | Longest step |\n|---|---:|---:|")
    let clock = ContinuousClock()
    for name in ["First", "Again"] {
        let start = clock.now
        var rescan = ScheduledRescan()
        try await indexer.matchLeftovers(&rescan)
        print("| \(name) | \(String(format: "%.2f", (clock.now - start) / .seconds(1))) s | |")
    }
    // Asking for the steps all the time makes the whole slower.
    let measurement = try await measureSteps(of: indexer) {
        var rescan = ScheduledRescan()
        try await indexer.matchLeftovers(&rescan)
    }
    print("| With others who wait | \(String(format: "%.2f", measurement.total)) s |",
          "\(String(format: "%.1f", measurement.longestStep)) ms |")
    let newCount = try await DatabaseQueue(path: path).read { db in
        try Int.fetchOne(db, sql: "SELECT count(*) FROM media_items WHERE is_provisional = 1")
    }
    guard newCount == photosOfASize * sizeCount else {
        throw WrongResult(reason: "Matching compared photos that have to wait.")
    }
}
