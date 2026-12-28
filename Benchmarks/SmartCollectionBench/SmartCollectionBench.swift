import Foundation
import GRDB
import ChidoriDomain
import ChidoriPersistence
import ChidoriServices

// Benchmark of smart collections (decision 0023): how long does it take to find the
// photos of a collection in the largest library, by label, keyword, number of keywords,
// capture date, folder and path, and with other collections that it uses or leaves out?
//
// How long does it take to open one, in several orders? Set CHIDORI_OPENING_ONLY to measure
// only that.
//
// It makes a catalog of its own in a temporary folder and removes it again, and
// also what an interrupted run left there. It never opens the real one and never reads the
// NAS.

private let photoCount = 3_500_000
private let folderCount = 3_900
private let keywordCount = 2_000
/// Has 100 of the other folders inside it.
private let groupFolderID: Int64 = 3
private let firstDate: Int64 = 1_100_000_000_000
private let millisecondsPerYear: Int64 = 31_557_600_000

/// Writes the rows with SQL, because indexing so many files would take too long. The
/// production code makes the schema.
///
/// The photos of about 20 years are spread over all folders. Every third one has 5
/// keywords, every 21st a label, every 20th is a video, and every 50th has no date. The
/// first keyword has half of all others nested in it, as in the benchmark of keywords.
private func fill(_ path: String) throws {
    _ = try CatalogDatabase(path: path)
    let queue = try DatabaseQueue(path: path)
    try queue.write { db in
        try db.execute(sql: """
            INSERT INTO volumes (identity_key, kind) VALUES ('server/share', 'network');
            INSERT INTO folders (volume_id, parent_id, display_name, display_path, canonical_key, index_state,
                last_checked_at)
            VALUES (1, NULL, 'library', 'library', 'library', 'indexed', 1);
            WITH RECURSIVE numbers(n) AS (SELECT 2 UNION ALL SELECT n + 1 FROM numbers WHERE n < \(folderCount))
            INSERT INTO folders (volume_id, parent_id, display_name, display_path, canonical_key, index_state,
                last_checked_at)
            SELECT 1, 1, 'album ' || n, 'library/album ' || n, 'library/album ' || n, 'indexed', 1 FROM numbers;
            UPDATE folders SET parent_id = \(groupFolderID)
            WHERE id > \(groupFolderID) AND id <= \(groupFolderID + 100);

            WITH RECURSIVE numbers(n) AS (SELECT 1 UNION ALL SELECT n + 1 FROM numbers WHERE n < \(photoCount))
            INSERT INTO media_items (folder_id, kind, display_name, canonical_name, capture_date, width, height,
                file_size, modified_at, date_added, quick_hash, color_label)
            SELECT 2 + n % (\(folderCount) - 1), CASE WHEN n % 20 = 0 THEN 'video' ELSE 'photo' END,
                'img_20190304_' || n || '.jpg', 'img_20190304_' || n || '.jpg',
                CASE WHEN n % 50 > 0 THEN \(firstDate) + n * 180000 END, 4032, 3024,
                1000000 + n, \(firstDate) + n * 1000, 1, randomblob(32),
                CASE WHEN n % 42 = 0 THEN 'red' WHEN n % 21 = 0 THEN 'blue' END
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

private func number(_ value: Int) throws -> NumberOfKeywords {
    guard let number = NumberOfKeywords(value) else { throw CatalogError.invalidRuleTree }
    return number
}

private struct Bench {
    let catalog: CatalogDatabase

    @discardableResult
    func save(_ rule: CollectionRule) throws -> CollectionRule {
        // Two collections can't have the same name.
        let name = try CollectionName("Some \(catalog.smartCollections().count)")
        return .collection(try catalog.createSmartCollection(named: name, rules: RuleTree(rule)).id)
    }

    /// Saves the rule as a collection, finds its items five times, and prints the median
    /// and the longest time.
    func measure(_ name: String, _ rule: CollectionRule) async throws {
        guard case .collection(let id) = try save(rule) else { return }
        let clock = ContinuousClock()
        var times: [Double] = []
        var found = 0
        for _ in 0..<5 {
            let start = clock.now
            found = try await catalog.itemIDs(inSmartCollection: id).count
            times.append((clock.now - start) / .seconds(1))
        }
        times.sort()
        let texts = [times[2], times[4]].map { String(format: "%.2f s", $0) }
        print("| \(name) | \(found) | \(texts[0]) | \(texts[1]) |")
    }

    /// Opening one: finding its items and bringing them into an order, which is all that the
    /// window waits for apart from the first page. Then Update, which finds them again and
    /// compares them with the order.
    func measureOpening(_ name: String, _ rule: CollectionRule) async throws {
        guard case .collection(let id) = try save(rule) else { return }
        func measure(_ order: String, _ read: () async throws -> Int) async throws {
            let clock = ContinuousClock()
            var times: [Double] = []
            var found = 0
            for _ in 0..<5 {
                let start = clock.now
                found = try await read()
                times.append((clock.now - start) / .seconds(1))
            }
            times.sort()
            let texts = [times[2], times[4]].map { String(format: "%.2f s", $0) }
            print("| \(name) | \(order) | \(found) | \(texts[0]) | \(texts[1]) |")
        }
        for (text, order) in [("Filename", StoredSortOrder.filename), ("Capture date", .captureDate)] {
            try await measure(text) {
                try await catalog.sortedItemIDs(of: .collection(id), by: order).itemIDs.count
            }
        }
        guard let half = ShuffleStrength(0.5) else { return }
        for (text, configuration) in [
            ("Uniform", ShuffleConfiguration.uniform), ("Stratified by folder", .stratified(by: .folder)),
            ("Weighted by folder", .weighted(by: .folder, strength: half)),
            ("Distributed by folder", .distributed(by: .folder)), ("Hierarchical", .hierarchical()),
        ] {
            try await measure(text) {
                let read = try await catalog.shuffleInput(
                    of: .collection(id), for: configuration, checkCancellation: {})
                return try OrderingSession(
                    of: .collection(id), read: read, configuration: configuration,
                    seed: ShuffleSeed(rawValue: 1)).snapshot.count
            }
        }
        let sessions = OrderingSessions(
            catalog: catalog, seed: ShuffleSeed(rawValue: 1), makeSeed: { ShuffleSeed(rawValue: 1) })
        _ = try await sessions.start(.collection(id), configuration: .uniform)
        try await measure("Uniform, Update") {
            try await sessions.refresh(.update, of: .collection(id))?.session.snapshot.count ?? 0
        }
        _ = try await sessions.start(.collection(id), sortedBy: .filename)
        try await measure("Filename, Update") {
            try await sessions.refresh(.update, of: .collection(id))?.session.snapshot.count ?? 0
        }
    }

    func runOpening() async throws {
        print("| \(photoCount) photos | Order | Found | Median | Longest |\n|---|---|---:|---:|---:|")
        try await measureOpening("Label", .label(.red))
        try await measureOpening("Keyword with 1,000 nested ones", .keyword(1, includesNested: true))
        try await measureOpening("Number of keywords is at least 2", .numberOfKeywords(.atLeast(number(2))))
        try await measureOpening("Number of keywords is less than 2", .numberOfKeywords(.lessThan(number(2))))
        try await measureOpening("No label", .label(nil))
    }

    func run() async throws {
        print("| \(photoCount) photos | Found | Median | Longest |\n|---|---:|---:|---:|")
        guard let year = CaptureDateRange(from: firstDate + millisecondsPerYear, before: firstDate + 2 * millisecondsPerYear)
        else { return }
        let red = CollectionRule.label(.red)
        let many = CollectionRule.keyword(1, includesNested: true)
        let few = CollectionRule.keyword(1_999, includesNested: true)
        try await measure("Label", red)
        try await measure("No label", .label(nil))
        try await measure("Capture date, one year", .captured(year))
        try await measure("Folder with 100 subfolders", .folder(groupFolderID, includesSubfolders: true))
        try await measure("Keyword with few photos", few)
        try await measure("Keyword with 1,000 nested ones", many)
        try await measure("Not that keyword", .not(many))
        try await measure("No keyword", .noKeyword)
        let five = try number(5), two = try number(2)
        try await measure("Number of keywords is 5", .numberOfKeywords(.exactly(five)))
        try await measure("Number of keywords is not 5", .not(.numberOfKeywords(.exactly(five))))
        try await measure("Number of keywords is at least 2", .numberOfKeywords(.atLeast(two)))
        try await measure("Number of keywords is less than 2", .numberOfKeywords(.lessThan(two)))
        try await measure("Number of keywords is any of 2, 3, 4 and 5", .any((2...5).map { .numberOfKeywords(.exactly(try number($0))) }))
        try await measure("That keyword, one year and red, the keyword first", .all([many, .captured(year), red]))
        try await measure("The same, the keyword last", .all([red, .captured(year), many]))
        for count in [10, 100] as [Int64] {
            let keywords = (11...10 + count).map { CollectionRule.keyword($0, includesNested: true) }
            try await measure("Any of \(count) keywords", .any(keywords))
        }

        // Texts that only folders have, only filenames, a folder and the start of a filename
        // together, and nothing: the last one has to search every filename to its end.
        func path(_ text: String) throws -> CollectionRule {
            guard let text = PathText(text) else { throw CatalogError.invalidRuleTree }
            return .pathContains(text)
        }
        let inFolders = try path("/Album 12/"), inFilenames = try path("_1234"), inNone = try path("Winter")
        try await measure("Path contains a whole folder name", inFolders)
        try await measure("Path contains a part of folder names", path("album 1"))
        try await measure("Path contains a part of filenames", inFilenames)
        try await measure("Path contains a folder name and the start of a filename", path("Album 12/IMG"))
        try await measure("Path contains a text that no path has", inNone)
        try await measure("Path doesn't contain that text", .not(inNone))
        try await measure("Path doesn't contain a part of filenames", .not(inFilenames))
        try await measure("Path contains any of 10 texts that no path has", .any((0..<10).map { try path("Winter \($0)") }))

        let base = try save(.all([many, .not(red)]))
        try await measure("In another collection, and a part of filenames in the path", .all([inFilenames, base]))
        try await measure("A part of filenames in the path, but not in another collection", .all([inFilenames, .not(base)]))
        try await measure("In another collection, and one year", .all([base, .captured(year)]))
        try await measure("One year, but not in another collection", .all([.captured(year), .not(base)]))
        let left = try save(.any([base, .kind(.video)]))
        let right = try save(.all([.not(base), .noKeyword]))
        try await measure("Two collections that share a third one", .any([left, right]))

        // Each uses the one before twice, so none can be put in its place.
        for count in [3, 5, 10] {
            var last = red
            for _ in 1...count {
                last = try save(.any([.all([last, .kind(.photo)]), .all([.not(last), .kind(.video)])]))
            }
            try await measure("\(count) shared collections in a row", .any([last, .all([last, .label(nil)])]))
        }
    }
}

private let directoryPrefix = "chidori-smart-collection-bench-"

/// Removes the catalogs of earlier runs. One that is ended from outside, by Ctrl-C or the
/// time limit, never gets to its `defer`, and leaves several gigabytes behind.
///
/// Only one run at a time: this would also remove the catalog of another one.
private func removeLeftovers(in parent: URL) throws {
    let contents = try FileManager.default.contentsOfDirectory(at: parent, includingPropertiesForKeys: [.isDirectoryKey])
    for url in contents where url.lastPathComponent.hasPrefix(directoryPrefix) {
        // False for a link to a folder.
        guard try url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true else { continue }
        try FileManager.default.removeItem(at: url)
    }
}

@main
struct SmartCollectionBench {
    static func main() async throws {
        let parent = FileManager.default.temporaryDirectory
        try removeLeftovers(in: parent)
        let directory = parent.appendingPathComponent("\(directoryPrefix)\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let path = directory.appendingPathComponent("catalog.sqlite").path
        try fill(path)
        let bench = Bench(catalog: try CatalogDatabase(path: path))
        if ProcessInfo.processInfo.environment["CHIDORI_OPENING_ONLY"] == nil {
            try await bench.run()
            print("")
        }
        try await bench.runOpening()
    }
}
