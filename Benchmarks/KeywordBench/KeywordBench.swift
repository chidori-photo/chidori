import Foundation
import GRDB
import ChidoriDomain
import ChidoriServices
import ChidoriPersistence

// Benchmark of keywords (decision 0021): how long do adding, removing, undoing and counting
// them take for 10,000 selected photos? And how long does a scheduled rescan look for
// photos with keywords but no fingerprint (decision 0017) in the largest library? And
// how long does a filter take, from the question to the photos in their order? How long
// do renaming a keyword and deleting one with half of all others in it take? And
// renaming and moving one among 2,000 and 10,000 keywords?
//
// It makes catalogs of its own in a temporary folder and removes them again. It never
// opens the real one and never reads the NAS.

private let largeFolderID: Int64 = 2
/// With its subfolders, it has about 100,000 photos.
private let groupFolderID: Int64 = 3
private let selectionSize = 10_000
private let keywordCount = 2_000

/// Writes the rows with SQL, because indexing so many files would take too long. The
/// production code makes the schema.
/// - Parameter hashedEvery: 1 if every photo has a fingerprint, 2 if every second has one, and so on.
private func fill(
    _ path: String, photoCount: Int, folderCount: Int, hashedEvery: Int, keywordCount: Int = keywordCount
) throws {
    _ = try CatalogDatabase(path: path)
    let queue = try DatabaseQueue(path: path)
    try queue.write { db in
        // The first folder below the root has 10,000 photos, and the others share the
        // rest. There are 10 keywords at the top, and each of the first ones has 10 inside it.
        try db.execute(sql: """
            INSERT INTO volumes (identity_key, kind) VALUES ('server/share', 'network');
            INSERT INTO folders (volume_id, parent_id, display_name, display_path, canonical_key, index_state,
                last_checked_at)
            VALUES (1, NULL, 'library', 'library', 'library', 'indexed', 1);
            WITH RECURSIVE numbers(n) AS (SELECT 2 UNION ALL SELECT n + 1 FROM numbers WHERE n <= \(folderCount))
            INSERT INTO folders (volume_id, parent_id, display_name, display_path, canonical_key, index_state,
                last_checked_at)
            SELECT 1, 1, 'album ' || n, 'library/album ' || n, 'library/album ' || n, 'indexed', 1 FROM numbers;

            WITH RECURSIVE numbers(n) AS (SELECT 1 UNION ALL SELECT n + 1 FROM numbers WHERE n < \(photoCount))
            INSERT INTO media_items (folder_id, kind, display_name, canonical_name, capture_date, width, height,
                file_size, modified_at, date_added, quick_hash)
            SELECT CASE WHEN n % \(photoCount / selectionSize) = 0 THEN \(largeFolderID)
                    ELSE 3 + n % (\(folderCount) - 1) END, 'photo',
                'img_20190304_' || n || '.jpg', 'img_20190304_' || n || '.jpg', 1100000000000 + n * 1000, 4032, 3024,
                1000000 + n, 1100000000000 + n * 1000, 1, CASE WHEN n % \(hashedEvery) = 0 THEN randomblob(32) END
            FROM numbers;

            WITH RECURSIVE numbers(n) AS (SELECT 1 UNION ALL SELECT n + 1 FROM numbers WHERE n < \(keywordCount))
            INSERT INTO keywords (id, parent_id, name, canonical_name)
            SELECT n, CASE WHEN n > 10 THEN (n + 9) / 10 - 1 END, 'keyword ' || n, 'keyword ' || n FROM numbers;
            """)
    }
    try queue.writeWithoutTransaction { _ = try $0.checkpoint(.truncate) }
    try queue.close()
}

/// Gives 5 of the keywords to every photo whose ID can be divided by `divisor`.
private func link(_ path: String, every divisor: Int) throws {
    let queue = try DatabaseQueue(path: path)
    try queue.write { db in
        try db.execute(sql: """
            INSERT INTO media_item_keywords (item_id, keyword_id)
            SELECT items.id, 1 + (items.id * 31 + links.value * 397) % \(keywordCount)
            FROM media_items AS items CROSS JOIN json_each('[1, 2, 3, 4, 5]') AS links WHERE items.id % \(divisor) = 0
            """)
    }
    try queue.writeWithoutTransaction { _ = try $0.checkpoint(.truncate) }
    try queue.close()
}

/// Times the search of a scheduled rescan through all folders five times. Between two
/// steps, the app can do something else, so the longest step counts too.
private func measureSearch(_ path: String, _ name: String) throws {
    let catalog = try CatalogDatabase(path: path)
    let folderIDs = try catalog.folders().map(\.id)
    let clock = ContinuousClock()
    for size in [200, 50] {
        var totals: [Double] = []
        var longest = 0.0
        var found = 0
        for _ in 0..<5 {
            found = 0
            var total = 0.0
            for start in stride(from: 0, to: folderIDs.count, by: size) {
                let step = Array(folderIDs[start..<min(start + size, folderIDs.count)])
                let time = try clock.measure {
                    found += try catalog.annotatedItemIDsWithoutFingerprint(inFolders: step).count
                } / .milliseconds(1)
                total += time
                longest = max(longest, time)
            }
            totals.append(total)
        }
        totals.sort()
        print("| \(name), \(found) found, \(size) folders per step |",
              "\(String(format: "%.0f", totals[2])) ms | \(String(format: "%.1f", longest)) ms |")
    }
}

/// Times rating all photos, and undoing a keyword, a label and a rating for them.
private func measureUndo(
    _ catalog: CatalogDatabase, keywordID: Int64, _ shown: [MediaItem], _ name: String
) throws {
    func undo(_ action: String, _ change: () throws -> AnnotationChange) throws {
        var made: AnnotationChange?
        try measure("Undo \(action), \(name)", before: { made = try change() }) {
            guard let change = made, try catalog.undo(change).change.photoCount == shown.count
            else { throw WrongResult() }
        }
    }
    // Nobody has it before, so that all of them change.
    _ = try catalog.removeKeyword(keywordID, from: shown)
    let choices = [KeywordChoice.existing(keywordID)]
    try undo("adding a keyword") { .keywords(try catalog.addKeywords(choices, to: shown)) }
    try undo("a label") { .colorLabels(try catalog.setMediaItemColorLabels(shown, label: .red).change) }
    try undo("a rating") { .ratings(try catalog.setMediaItemRatings(shown, rating: .rejected).change) }
    try measure("Rate, \(name)", before: { _ = try catalog.setMediaItemRatings(shown, rating: .unrated) }) {
        _ = try catalog.setMediaItemRatings(shown, rating: .stars(.three))
    }
    _ = try catalog.addKeywords(choices, to: shown)
    try undo("removing a keyword") { .keywords(try catalog.removeKeyword(keywordID, from: shown)) }
}

/// Times `body` five times and prints the median and the longest one.
private func measure(_ name: String, before: () throws -> Void = {}, _ body: () throws -> Void) rethrows {
    let clock = ContinuousClock()
    var times: [Double] = []
    for _ in 0..<5 {
        try before()
        times.append(try clock.measure(body) / .milliseconds(1))
    }
    report(name, times)
}

private func report(_ name: String, _ times: [Double]) {
    let times = times.sorted()
    print("| \(name) | \(String(format: "%.1f", times[2])) ms | \(String(format: "%.1f", times[4])) ms |")
}

/// Times renaming and deleting the keyword that most others are nested in. The filters
/// need it afterwards, so every deletion is undone.
private func measureEditing(_ path: String) throws {
    let catalog = try CatalogDatabase(path: path)
    let keywords = PhotoKeywords(catalog: catalog, writer: catalog)
    let size = try keywords.deletionSize(of: 1)
    print("\n| A keyword with \(size.keywordCount - 1) nested ones and \(size.photoCount) photos | Median | Longest |")
    print("|---|---:|---:|")
    try measure("Count what deleting affects") { _ = try keywords.deletionSize(of: 1) }
    var isRenamed = false
    try measure("Rename it") {
        isRenamed.toggle()
        _ = try keywords.rename(1, to: isRenamed ? "Renamed" : "keyword 1")
    }
    _ = try keywords.rename(1, to: "keyword 1")
    var deleted = KeywordChange(.removed, matchCount: 0)
    try measure("Delete it", before: {
        if !deleted.photos.isEmpty { _ = try catalog.undo(.keywords(deleted)) }
    }) { deleted = try keywords.delete(1) }
    try measure("Undo that", before: {
        if try keywords.all().keyword(id: 1) != nil { deleted = try keywords.delete(1) }
    }) {
        guard try catalog.undo(.keywords(deleted)).change.photoCount == size.photoCount else { throw WrongResult() }
    }
}

/// Times changes to one keyword in small catalogs with many keywords. Each change reads all of
/// them to find out whether it is allowed.
private func measureKeywordCounts(_ directory: URL) throws {
    print("\n| Changing a keyword with 1,000 or more nested ones | Median | Longest |\n|---|---:|---:|")
    for count in [2_000, 10_000] {
        let path = directory.appendingPathComponent("keywords-\(count).sqlite").path
        try fill(path, photoCount: selectionSize, folderCount: 10, hashedEvery: 1, keywordCount: count)
        let catalog = try CatalogDatabase(path: path)
        let photo = try catalog.mediaItems(ids: [1])
        var number = 0
        try measure("Rename it, \(count) keywords") {
            number += 1
            _ = try catalog.renameKeyword(1, to: KeywordName("Renamed \(number)"))
        }
        // The photo has it, so that moving it changes nothing else.
        _ = try catalog.addKeywords([.existing(1)], to: photo)
        // Neither 2 nor 3 is inside it.
        var target: Int64 = 2
        func chooseTarget() throws { target = try catalog.keywordTree().keyword(id: 1)?.parentID == 2 ? 3 : 2 }
        func move() throws -> KeywordChange {
            let move = KeywordMove(1, into: .existing(target))
            let change = try catalog.addKeywords([.existing(1)], moving: [move], to: photo)
            guard change.moves.count == 1 else { throw WrongResult() }
            return change
        }
        try measure("Move it, \(count) keywords", before: chooseTarget) { _ = try move() }
        var moved = KeywordChange(.added, matchCount: 0)
        try measure("Undo that, \(count) keywords", before: {
            try chooseTarget()
            moved = try move()
        }) {
            guard try catalog.undo(.keywords(moved)).notMoved.isEmpty else { throw WrongResult() }
        }
    }
}

/// Prints how much memory the undo history needs for one step with 100,000 photos.
private func measureStep(_ path: String) throws {
    try fill(path, photoCount: 100_000, folderCount: 100, hashedEvery: 1)
    let catalog = try CatalogDatabase(path: path)
    let shown = try catalog.mediaItems(ids: Array(1...100_000))
    func usedMemory() -> Int {
        malloc_zone_pressure_relief(nil, 0)
        var statistics = malloc_statistics_t()
        malloc_zone_statistics(nil, &statistics)
        return statistics.size_in_use
    }
    // An average, because the arrays of the steps have room for different numbers of photos.
    func memory(of change: (Int) throws -> AnnotationChange) throws -> Double {
        var history = UndoHistory(maxPhotos: .max)
        for number in 1...10 { history.record(.removeLabel, try change(number)) }
        let used = usedMemory()
        guard history.state.undo != nil else { throw WrongResult() }
        // What is free without them is what they needed.
        history = UndoHistory()
        return Double(used - usedMemory()) / 10
    }
    let keywords = try memory { number in
        let names = try ["First", "Second", "Third"].map { try KeywordName("\($0) \(number)") }
        let choices = names.map { KeywordChoice.new(KeywordPath($0), inside: nil) }
        return .keywords(try catalog.addKeywords(choices, to: shown))
    }
    let labels = try memory { number in
        let label = number.isMultiple(of: 2) ? Label.red : .blue
        return .colorLabels(try catalog.setMediaItemColorLabels(shown, label: label).change)
    }
    print("| One step with \(shown.count) photos | Memory |\n|---|---:|")
    print("| 3 keywords added | \(String(format: "%.1f", keywords / 1_000_000)) MB |")
    print("| Label set | \(String(format: "%.1f", labels / 1_000_000)) MB |")
}

/// Puts 100 of the folders with about 1,000 photos each inside one of them, and gives
/// every 21st photo a color label. The paths no longer fit, which no filter looks at.
private func prepareFilters(_ path: String) throws {
    let queue = try DatabaseQueue(path: path)
    try queue.write { db in
        try db.execute(sql: """
            UPDATE folders SET parent_id = \(groupFolderID)
            WHERE id > \(groupFolderID) AND id < \(groupFolderID + 100);
            UPDATE media_items SET color_label = CASE WHEN id % 42 = 0 THEN 'red' ELSE 'blue' END WHERE id % 21 = 0;
            """)
    }
    try queue.writeWithoutTransaction { _ = try $0.checkpoint(.truncate) }
    try queue.close()
}

/// Times filters of a folder, a group of folders and the whole library, each in random
/// order. The most used keyword has about half of all others nested in it.
private func measureFilters(_ path: String) async throws {
    let catalog = try CatalogDatabase(path: path)
    let filterItems = FilterMediaItems(catalog: catalog)
    let clock = ContinuousClock()
    let filters = [
        ("a keyword with many nested", MediaFilter(keywordIDs: [1])),
        ("two keywords", MediaFilter(keywordIDs: [1, 2])),
        ("two keywords, a label or none", MediaFilter(keywordIDs: [1, 2], labels: [.red, nil])),
        ("no label", MediaFilter(labels: [nil])),
        ("a keyword that is gone", MediaFilter(keywordIDs: [999_999])),
    ]
    print("\n| Filter | Median | Longest |\n|---|---:|---:|")
    for population in [
        Population(folderID: largeFolderID), Population(folderID: groupFolderID, includesSubfolders: true),
        Population(folderID: 1, includesSubfolders: true),
    ] {
        var random = SplitMix64(seed: 7)
        let ids = try await catalog.itemIDs(of: population, newerThan: nil, checkCancellation: {}).itemIDs
        let snapshot = try MediaIDSnapshot(population: population, itemIDs: ids.shuffled(using: &random))
        for (name, filter) in filters {
            var times: [Double] = []
            var found = 0
            for _ in 0..<5 {
                let start = clock.now
                found = try await filterItems.execute(filter, in: snapshot).count
                times.append((clock.now - start) / .milliseconds(1))
            }
            report("\(snapshot.count) photos, \(name), \(found) found", times)
        }
    }
}

private struct WrongResult: Error {}

@main
struct KeywordBench {
    static func main() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("chidori-keyword-bench-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try measureStep(directory.appendingPathComponent("small.sqlite").path)
        try measureKeywordCounts(directory)
        let keywordPath = directory.appendingPathComponent("catalog.sqlite").path
        try measureKeywords(keywordPath)
        try measureEditing(keywordPath)
        try prepareFilters(keywordPath)
        try await measureFilters(keywordPath)

        // Most photos have no fingerprint, as in a library that was just indexed.
        // Every 17th gets keywords, and half of these have a fingerprint.
        let path = directory.appendingPathComponent("large.sqlite").path
        try fill(path, photoCount: 3_500_000, folderCount: 3_900, hashedEvery: 34)
        print("\n| Search in 3500000 photos | Median | Longest step |\n|---|---:|---:|")
        try measureSearch(path, "No keywords")
        try link(path, every: 17)
        try measureSearch(path, "\(3_500_000 / 17) photos with keywords")
    }

    private static func measureKeywords(_ path: String) throws {
        let photoCount = 1_000_000
        try fill(path, photoCount: photoCount, folderCount: 1_000, hashedEvery: 1)
        try link(path, every: 3)

        let catalog = try CatalogDatabase(path: path)
        let keywords = PhotoKeywords(catalog: catalog, writer: catalog)
        // 97 has no divisor in common with the number of folders.
        let allOver = (1...Int64(selectionSize)).map { $0 * 97 }
        let selections = [
            ("one folder", try catalog.mediaItems(inFolder: largeFolderID)),
            ("all over the library", try catalog.mediaItems(ids: allOver)),
        ]
        let choice = KeywordChoice.new(KeywordPath(try KeywordName("New")), inside: nil)
        print("\n| \(photoCount) photos, \(selectionSize) selected | Median | Longest |\n|---|---:|---:|")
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
            guard new.photos.isEmpty, let id = try keywords.counts(ofSelection: ids).onAll.max(by: { $0.value < $1.value })?.key
            else { throw WrongResult() }
            try measure("Remove it, \(name)", before: { _ = try keywords.add([.existing(id)], to: shown) }) {
                guard try keywords.remove(id, from: shown).photos.count == selectionSize else { throw WrongResult() }
            }
            try measureUndo(catalog, keywordID: id, shown, name)
            try measure("Count the keywords, \(name)") {
                guard try !keywords.counts(ofSelection: ids).onAll.isEmpty else { throw WrongResult() }
            }
        }
        // As many as can get a keyword at once.
        let many = try catalog.mediaItems(ids: (1...100_000).map { $0 * 9 })
        let new = try keywords.add([choice], to: many)
        guard many.count == 100_000, let id = new.photos.first?.keywordIDs.first else { throw WrongResult() }
        try measureUndo(catalog, keywordID: id, many, "100000 all over the library")
        try measure("Load all \(keywordCount) keywords") { _ = try keywords.all() }
        let tree = try keywords.all()
        try measure("Suggest keywords for one letter") { _ = tree.suggestions(for: "k") }
        try measure("Read the folder of \(selectionSize) photos") { _ = try catalog.mediaItems(inFolder: largeFolderID) }
    }
}
