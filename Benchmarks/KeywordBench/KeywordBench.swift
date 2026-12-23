import Foundation
import GRDB
import ChidoriDomain
import ChidoriServices
import ChidoriPersistence

// Benchmark of keywords (decision 0021): how long do adding, removing and counting
// them take for 10,000 selected photos?
//
// It makes a catalog of its own in a temporary folder and removes it again. It never
// opens the real one and never reads the NAS.

private let photoCount = 1_000_000
private let folderCount = 1_000
private let largeFolderID: Int64 = 2
private let selectionSize = 10_000
private let keywordCount = 2_000

/// Writes the rows with SQL, because indexing so many files would take too long. The
/// production code makes the schema.
private func fill(_ path: String) throws {
    _ = try CatalogDatabase(path: path)
    let queue = try DatabaseQueue(path: path)
    try queue.write { db in
        // The first folder below the root has 10,000 photos, and the others share the
        // rest. Every third photo has 5 of the keywords, of which each has 9 inside it.
        try db.execute(sql: """
            INSERT INTO volumes (identity_key, kind) VALUES ('server/share', 'network');
            INSERT INTO folders (volume_id, parent_id, display_name, display_path, canonical_key, index_state)
            VALUES (1, NULL, 'library', 'library', 'library', 'indexed');
            WITH RECURSIVE numbers(n) AS (SELECT 2 UNION ALL SELECT n + 1 FROM numbers WHERE n <= \(folderCount))
            INSERT INTO folders (volume_id, parent_id, display_name, display_path, canonical_key, index_state)
            SELECT 1, 1, 'album ' || n, 'library/album ' || n, 'library/album ' || n, 'indexed' FROM numbers;

            WITH RECURSIVE numbers(n) AS (SELECT 1 UNION ALL SELECT n + 1 FROM numbers WHERE n < \(photoCount))
            INSERT INTO media_items (folder_id, kind, display_name, canonical_name, capture_date, width, height,
                file_size, modified_at, date_added, quick_hash)
            SELECT CASE WHEN n % 100 = 0 THEN \(largeFolderID) ELSE 3 + n % (\(folderCount) - 1) END, 'photo',
                'img_20190304_' || n || '.jpg', 'img_20190304_' || n || '.jpg', 1100000000000 + n * 1000, 4032, 3024,
                1000000 + n, 1100000000000 + n * 1000, 1, randomblob(32)
            FROM numbers;

            WITH RECURSIVE numbers(n) AS (SELECT 1 UNION ALL SELECT n + 1 FROM numbers WHERE n < \(keywordCount))
            INSERT INTO keywords (id, parent_id, name, canonical_name)
            SELECT n, CASE WHEN n > 10 THEN (n + 9) / 10 - 1 END, 'keyword ' || n, 'keyword ' || n FROM numbers;

            INSERT INTO media_item_keywords (item_id, keyword_id)
            SELECT items.id, 1 + (items.id * 31 + links.value * 397) % \(keywordCount)
            FROM media_items AS items CROSS JOIN json_each('[1, 2, 3, 4, 5]') AS links WHERE items.id % 3 = 0;
            """)
    }
    try queue.writeWithoutTransaction { _ = try $0.checkpoint(.truncate) }
    try queue.close()
}

/// Times `body` five times and prints the median and the longest one.
private func measure(_ name: String, before: () throws -> Void = {}, _ body: () throws -> Void) rethrows {
    let clock = ContinuousClock()
    var times: [Double] = []
    for _ in 0..<5 {
        try before()
        times.append(try clock.measure(body) / .milliseconds(1))
    }
    times.sort()
    print("| \(name) | \(String(format: "%.1f", times[2])) ms | \(String(format: "%.1f", times[4])) ms |")
}

private struct WrongResult: Error {}

@main
struct KeywordBench {
    static func main() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("chidori-keyword-bench-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let path = directory.appendingPathComponent("catalog.sqlite").path
        try fill(path)

        let catalog = try CatalogDatabase(path: path)
        let keywords = PhotoKeywords(catalog: catalog, writer: catalog)
        // 97 has no divisor in common with the number of folders.
        let allOver = (1...Int64(selectionSize)).map { $0 * 97 }
        let selections = [
            ("one folder", try catalog.mediaItems(inFolder: largeFolderID)),
            ("all over the library", try catalog.mediaItems(ids: allOver)),
        ]
        let choice = KeywordChoice.new(KeywordPath(try KeywordName("New")), inside: nil)
        print("| \(photoCount) photos, \(selectionSize) selected | Median | Longest |\n|---|---:|---:|")
        for (name, shown) in selections {
            guard shown.count == selectionSize else { throw WrongResult() }
            let ids = Set(shown.map(\.id))
            // The first run creates it. The others start without any links to it.
            func remove() throws {
                guard let new = try keywords.all().keywords.first(where: { $0.name.text == "New" }) else { return }
                _ = try keywords.remove(new.id, from: shown)
            }
            try measure("Add a keyword, \(name)", before: remove) {
                guard try keywords.add([choice], to: shown).photos.count == selectionSize else { throw WrongResult() }
            }
            let new = try keywords.add([choice], to: shown)
            guard new.photos.isEmpty, let id = try keywords.counts(ofSelection: ids).max(by: { $0.value < $1.value })?.key
            else { throw WrongResult() }
            try measure("Remove it, \(name)", before: { _ = try keywords.add([.existing(id)], to: shown) }) {
                guard try keywords.remove(id, from: shown).photos.count == selectionSize else { throw WrongResult() }
            }
            try measure("Count the keywords, \(name)") {
                guard try !keywords.counts(ofSelection: ids).isEmpty else { throw WrongResult() }
            }
        }
        try measure("Load all \(keywordCount) keywords") { _ = try keywords.all() }
        let folderIDs = try catalog.folders().map(\.id)
        try measure("Find photos with labels or keywords but no fingerprint, whole library") {
            for start in stride(from: 0, to: folderIDs.count, by: 200) {
                _ = try catalog.annotatedItemIDsWithoutFingerprint(
                    inFolders: Array(folderIDs[start..<min(start + 200, folderIDs.count)]))
            }
        }
        let tree = try keywords.all()
        try measure("Suggest keywords for one letter") { _ = tree.suggestions(for: "k") }
        try measure("Read the folder of \(selectionSize) photos") { _ = try catalog.mediaItems(inFolder: largeFolderID) }
    }
}
