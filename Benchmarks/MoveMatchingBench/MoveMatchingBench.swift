import Darwin
import Foundation
import GRDB
import ChidoriDomain
import ChidoriServices
import ChidoriPersistence

// Benchmark of matching moved files (#455) right after a first index, when nearly every
// photo is provisional and 50,000 have a fingerprint. How long can another call, such as
// opening a folder, wait for the indexer? And how much memory does matching need?
//
// The goals are less than 100 ms for the longest step, less than 200 ms until an opened
// folder is checked, and the same memory whatever the size of the library.
//
// It also times the search for twins (#513), which every scheduled rescan makes: labeled photos
// with the size and time of another one.
//
// And it times how photos without a fingerprint are found after a check (#633). The catalog has
// one connection, so each step also holds up whoever wants to write.
//
// So does each step of the search for photos that can be copies (#547). It is timed once with every
// seventh photo of the same size, and once with all of them.
//
// And it times how long the details take to find out whether a folder can be moved (#1055), for the
// whole library and for one folder. That is one read in the background, and others can read and write
// meanwhile.
//
// It makes catalogs of its own in a temporary folder and removes them again. It never
// opens the real one and never reads the NAS.

private let hashedCount = 50_000
private let folderCount = 3_900
/// Every seventh photo has this size, as with a camera that writes files of the same size.
/// Most of them have no fingerprint, so this size has to wait.
private let sharedSize = 25_000_000
/// So many of the new photos were moved: a missing one has the same fingerprint.
private let movedCount = 1_000

private struct WrongResult: Error {
    let reason: String
}

/// A NAS on which every folder is empty. Matching reads no file here, because no photo that
/// still counts as present has the fingerprint of a new one.
struct EmptyNAS: FileSystem, ImageDecoder, VolumeConnection, ContentHasher {
    func listDirectory(atPath path: String) throws -> [FileEntry] { [] }
    func entryKind(atPath path: String) throws -> FileEntryKind? { .directory }
    func entry(atPath path: String) throws -> FileEntry? {
        FileEntry(name: String(path.split(separator: "/").last ?? ""), kind: .directory)
    }
    func openedEntry(atPath path: String, onVolumeAt mountPath: String) throws -> FileEntry? {
        try entry(atPath: path)
    }
    func folderModificationTime(atPath path: String) throws -> Int64? { nil }
    func photoMetadata(atPath path: String) throws -> PhotoMetadata { throw ImageDecodingError.unreadable }
    func videoMetadata(atPath path: String, cancellation: ReadCancellation) throws -> VideoMetadata { throw ImageDecodingError.unreadable }
    func currentMount(of volume: Volume) -> VolumeMount? { VolumeMount(path: "/Volumes/Bench", sessionID: 1) }
    func readFirstBytes(atPath path: String) -> UncachedReadResult { .succeeded }
    func quickFingerprint(atPath path: String, size: Int64, modifiedAt: Int64) throws -> ContentFingerprint {
        throw ContentHashingError.notFound
    }
}

/// Writes the rows with SQL, because indexing so many files would take too long. The
/// production code makes the schema. Returns the ID of an empty folder.
private func fill(_ path: String, photoCount: Int) throws -> Int64 {
    let catalog = try CatalogDatabase(path: path)
    guard let identity = VolumeIdentity(networkServer: "server", share: "share") else {
        throw WrongResult(reason: "The volume has no identity.")
    }
    let root = try catalog.addRootFolder(
        AddRootFolderCommand(volumeIdentity: identity, rootPath: RelativePath("library"))
    )
    let hashedEvery = photoCount / hashedCount
    let queue = try DatabaseQueue(path: path)
    try queue.write { db in
        // The root folder has the ID 1, and the last folder stays empty.
        try db.execute(sql: """
            WITH RECURSIVE numbers(n) AS (SELECT 2 UNION ALL SELECT n + 1 FROM numbers WHERE n < \(folderCount))
            INSERT INTO folders (id, volume_id, parent_id, display_name, display_path, canonical_key,
                index_state, last_checked_at)
            SELECT n, \(root.volumeID), \(root.id), 'album ' || n, 'library/album ' || n, 'library/album ' || n,
                'indexed', 1
            FROM numbers;

            WITH RECURSIVE numbers(n) AS (SELECT 1 UNION ALL SELECT n + 1 FROM numbers WHERE n < \(photoCount))
            INSERT INTO media_items (id, folder_id, kind, display_name, canonical_name, capture_date, width, height,
                file_size, modified_at, date_added, quick_hash, is_provisional)
            SELECT n, 2 + n % (\(folderCount) - 2), 'photo',
                'img_20190304_' || n || '.jpg', 'img_20190304_' || n || '.jpg', 1100000000000 + n * 1000, 4032, 3024,
                CASE WHEN n / \(hashedEvery) % 7 = 0 THEN \(sharedSize) ELSE \(sharedSize) + n END,
                1100000000000 + n * 1000, 1, CASE WHEN n % \(hashedEvery) = 0 THEN randomblob(32) END, 1
            FROM numbers;

            INSERT INTO media_items (folder_id, kind, display_name, canonical_name, file_size, modified_at,
                date_added, quick_hash, is_missing)
            SELECT folder_id, 'photo', 'old_' || display_name, 'old_' || canonical_name, file_size, modified_at,
                date_added, quick_hash, 1
            FROM media_items WHERE quick_hash IS NOT NULL AND file_size <> \(sharedSize) ORDER BY id LIMIT \(movedCount);
            """)
    }
    try queue.writeWithoutTransaction { _ = try $0.checkpoint(.truncate) }
    try queue.close()
    return Int64(folderCount)
}

/// The memory this process uses now, in MB, as Activity Monitor shows it.
private func usedMemory() -> Double {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
    // The C function fills in a list of numbers. This lets it write into the struct instead.
    let result = withUnsafeMutablePointer(to: &info) { pointer in
        pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
            task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
        }
    }
    return result == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : .nan
}

struct Measurement {
    var total = 0.0
    var longestStep = 0.0
    var peakMemory = 0.0
}

/// Runs `body` and asks the indexer for nothing again and again meanwhile. An actor answers
/// only between two steps of its work, so the longest answer is the longest step.
func measureSteps(
    of indexer: CatalogIndexer, while body: @escaping @Sendable () async throws -> Void
) async throws -> Measurement {
    let clock = ContinuousClock()
    let watch = Task {
        var measurement = Measurement()
        while !Task.isCancelled {
            let start = clock.now
            await indexer.readFingerprints(ofItems: [])
            measurement.longestStep = max(measurement.longestStep, (clock.now - start) / .milliseconds(1))
            measurement.peakMemory = max(measurement.peakMemory, usedMemory())
        }
        return measurement
    }
    let start = clock.now
    let result = await Task { try await body() }.result
    let total = (clock.now - start) / .seconds(1)
    watch.cancel()
    var measurement = await watch.value
    measurement.total = total
    try result.get()
    return measurement
}

/// Opens a folder at different moments of matching, and returns how long its check took
/// each time, in ms.
private func measureOpening(_ folderID: Int64, _ indexer: CatalogIndexer) async throws -> [Double] {
    let clock = ContinuousClock()
    var times: [Double] = []
    for delay in [0, 5, 20, 50, 100, 200, 500, 1_000, 1_500, 2_000] {
        let matching = Task {
            var rescan = ScheduledRescan()
            try await indexer.matchLeftovers(&rescan)
        }
        try await Task.sleep(for: .milliseconds(delay))
        let start = clock.now
        _ = try await indexer.rescanFolder(folderID, policy: .folderOpen)
        times.append((clock.now - start) / .milliseconds(1))
        // It ended because the folder was opened, or was done already.
        _ = await matching.result
    }
    return times.sorted()
}

/// Labels every 50th photo, and gives every tenth of those the size and time of the photo
/// before it, unless matching has removed that. A thousand of them are missing. One in seven
/// still has the shared size.
private func addTwins(_ path: String) throws {
    let queue = try DatabaseQueue(path: path)
    try queue.write { db in
        try db.execute(sql: """
            UPDATE media_items SET color_label = 'red', quick_hash = coalesce(quick_hash, randomblob(32))
            WHERE id % 50 = 0;
            UPDATE media_items SET (file_size, modified_at) =
                (SELECT file_size, modified_at FROM media_items AS other WHERE other.id = media_items.id - 1)
            WHERE id % 500 = 0 AND EXISTS (SELECT 1 FROM media_items AS other WHERE other.id = media_items.id - 1);
            UPDATE media_items SET is_missing = 1, missing_since = 1 WHERE id % 500 = 0 AND id <= 500000;
            """)
    }
    try queue.close()
}

/// Does what `CatalogIndexer.findTwins` does, with steps of the same size. Returns the time of
/// each step in ms.
private func findTwins(_ catalog: CatalogDatabase) throws -> (steps: [Double], labeled: Int, toRead: Int) {
    let clock = ContinuousClock()
    var steps: [Double] = []
    func step<Value>(_ body: () throws -> Value) rethrows -> Value {
        let start = clock.now
        defer { steps.append((clock.now - start) / .milliseconds(1)) }
        return try body()
    }
    func batches(_ read: ([Int64]) throws -> [Int64]) throws -> [[Int64]] {
        var ids: [Int64] = []
        for start in stride(from: 1, through: folderCount, by: 50) {
            let folders = (start..<start + 50).map(Int64.init)
            ids += try step { try read(folders) }
        }
        return stride(from: 0, to: ids.count, by: 2_000).map { Array(ids[$0..<min($0 + 2_000, ids.count)]) }
    }
    var toRead: Set<Int64> = []
    let present = try batches(catalog.annotatedItemIDsWithFingerprint)
    for batch in present { toRead.formUnion(try step { try catalog.itemIDsWithTwins(among: batch, includingCopies: false) }) }
    let missing = try batches(catalog.missingItemIDsToFollow)
    for batch in missing {
        toRead.formUnion(try step { try catalog.presentTwinIDs(ofMissingItems: batch, limit: .max) })
    }
    return (steps, (present + missing).joined().count, toRead.count)
}

/// Does what `CatalogIndexer.fingerprintWhatIsLeft` does to find photos, with steps of the same
/// size, and reads none. Returns the time of each step in ms: of finding those that can be a
/// missing photo or wait to be compared, and of finding all others.
private func findWhatIsLeft(_ catalog: CatalogDatabase) throws -> (first: [Double], others: [Double], count: Int) {
    let clock = ContinuousClock()
    var steps: [Double] = []
    func step<Value>(_ body: () throws -> Value) rethrows -> Value {
        let start = clock.now
        defer { steps.append((clock.now - start) / .milliseconds(1)) }
        return try body()
    }
    let folders = stride(from: 1, through: folderCount, by: 50).map { start in (start..<start + 50).map(Int64.init) }
    var sizes: Set<Int64> = []
    for batch in folders { sizes.formUnion(try step { try catalog.missingFileSizesToMatch(inFolders: batch) }) }
    var last: Int64 = 0
    while let size = try step({ try catalog.nextFileSizeToMatch(after: last) }) {
        sizes.insert(size)
        last = size
    }
    let sorted = sizes.sorted()
    for start in stride(from: 0, to: sorted.count, by: 200) {
        let batch = Array(sorted[start..<min(start + 200, sorted.count)])
        _ = try step { try catalog.itemIDsWithoutFingerprint(fileSizes: batch) }
    }
    let first = steps
    steps = []
    var count = 0
    for batch in folders { count += try step { try catalog.itemIDsWithoutFingerprint(inFolders: batch) }.count }
    return (first, steps, count)
}

/// Does what `CatalogIndexer.fingerprintPossibleCopies` does to find photos, with steps of the same
/// size, and reads none. Returns the time of each step in ms.
private func findSharedSizes(_ catalog: CatalogDatabase) throws -> (steps: [Double], found: Int) {
    let clock = ContinuousClock()
    var steps: [Double] = []
    var found = 0
    var last: SizePosition?
    repeat {
        let start = clock.now
        let step = try catalog.itemsOfSharedSizes(after: last, limit: 5_000)
        steps.append((clock.now - start) / .milliseconds(1))
        found += step.items.count
        last = step.last
    } while last != nil
    return (steps, found)
}

private func giveAllTheSameSize(_ path: String) throws {
    let queue = try DatabaseQueue(path: path)
    try queue.write { try $0.execute(sql: "UPDATE media_items SET file_size = ?", arguments: [sharedSize]) }
    try queue.close()
}

/// Gives every photo a fingerprint, as after months.
private func hashEverything(_ path: String) throws {
    let queue = try DatabaseQueue(path: path)
    try queue.write { db in
        try db.execute(sql: """
            UPDATE media_items SET quick_hash = coalesce(quick_hash, randomblob(32)), is_provisional = 0
            WHERE quick_hash IS NULL OR is_provisional = 1
            """)
    }
    try queue.close()
}

/// Gives every fourth photo a label.
private func labelManyPhotos(_ path: String) throws {
    let queue = try DatabaseQueue(path: path)
    try queue.write { try $0.execute(sql: "UPDATE media_items SET color_label = 'red' WHERE id % 4 = 0") }
    try queue.close()
}

private func text(_ value: Double) -> String { String(format: "%.1f", value) }

@main
struct MoveMatchingBench {
    static func main() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("chidori-move-matching-bench-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        if ProcessInfo.processInfo.environment["CHIDORI_CHANGED_FOLDERS"] != nil {
            return try await measureChangedFolders(in: directory)
        }
        if ProcessInfo.processInfo.environment["CHIDORI_INDEX_JOBS"] != nil {
            return try await measureIndexJobs(in: directory)
        }
        if let count = ProcessInfo.processInfo.environment["CHIDORI_BLOCKED_SIZES"].flatMap(Int.init) {
            return try await measureBlockedSizes(count, in: directory)
        }
        if ProcessInfo.processInfo.environment["CHIDORI_MISSING_FOLDERS"] != nil {
            try await measureMissingFolders(in: directory)
            return try await measureRenamedFolders(in: directory)
        }
        if ProcessInfo.processInfo.environment["CHIDORI_READING_LEFT"] != nil {
            return try await measureReadingLeft(in: directory)
        }
        // The smaller library has as many fingerprints, so it should need as much memory.
        for photoCount in [350_000, 3_500_000] {
            try await measure(directory.appendingPathComponent("\(photoCount).sqlite").path, photoCount)
        }
    }

    private static func measure(_ path: String, _ photoCount: Int) async throws {
        let emptyFolderID = try fill(path, photoCount: photoCount)
        let catalog = try CatalogDatabase(path: path)
        let nas = EmptyNAS()
        let indexer = CatalogIndexer(
            store: catalog, writer: catalog, fileSystem: nas, decoder: nas, connection: nas,
            contentHasher: nas, clock: SystemCatalogClock(), randomSeed: 7,
            eventLog: nil
        )
        print("\n\(photoCount) provisional photos, \(hashedCount) with a fingerprint\n")
        print("| Matching | Time | Longest step | Memory before | Most memory |\n|---|---:|---:|---:|---:|")
        // The first run compares all photos that it can. The second finds only those left that
        // have to wait.
        for name in ["Compare all", "Again"] {
            let before = usedMemory()
            let measurement = try await measureSteps(of: indexer) {
                var rescan = ScheduledRescan()
                try await indexer.matchLeftovers(&rescan)
            }
            print("| \(name) | \(text(measurement.total)) s | \(text(measurement.longestStep)) ms |",
                  "\(text(before)) MB | \(text(measurement.peakMemory)) MB |")
        }
        // Only the size that many photos share still waits.
        guard try catalog.nextFileSizeToMatch(after: 0) == Int64(sharedSize),
              try catalog.nextFileSizeToMatch(after: Int64(sharedSize)) == nil else {
            throw WrongResult(reason: "Matching didn't compare the photos it should.")
        }
        let times = try await measureOpening(emptyFolderID, indexer)
        print("\n| Opening a folder meanwhile | Median | Longest |\n|---|---:|---:|")
        print("| Until it is checked | \(text(times[times.count / 2])) ms | \(text(times[times.count - 1])) ms |")
        try addTwins(path)
        print("\n| Search for twins | Labeled photos | To read again | Time | Longest step |\n|---|---:|---:|---:|---:|")
        for name in ["First", "Again"] {
            let (steps, labeled, toRead) = try findTwins(catalog)
            print("| \(name) | \(labeled) | \(toRead) | \(text(steps.reduce(0, +) / 1_000)) s | \(text(steps.max() ?? 0)) ms |")
        }
        print("\n| Photos without a fingerprint | Left | Which come first | Longest step | The others | Longest step |")
        print("|---|---:|---:|---:|---:|---:|")
        for name in ["Nearly all", "None"] {
            if name == "None" { try hashEverything(path) }
            let (first, others, count) = try findWhatIsLeft(catalog)
            print("| \(name) | \(count) | \(text(first.reduce(0, +) / 1_000)) s | \(text(first.max() ?? 0)) ms |",
                  "\(text(others.reduce(0, +) / 1_000)) s | \(text(others.max() ?? 0)) ms |")
        }
        try labelManyPhotos(path)
        print("\n| Whether a folder can be moved | Labeled photos | Time | Most memory |\n|---|---:|---:|---:|")
        for (name, folderID) in [("The whole library", Int64(1)), ("Again", 1), ("One folder", 2), ("Again", 2)] {
            let clock = ContinuousClock()
            let watch = Task {
                var most = 0.0
                while !Task.isCancelled {
                    most = max(most, usedMemory())
                    try? await Task.sleep(for: .milliseconds(5))
                }
                return most
            }
            let start = clock.now
            let readiness = try await catalog.moveReadiness(ofFolder: folderID, at: 2, failures: ReadFailures())
            let time = (clock.now - start) / .milliseconds(1)
            watch.cancel()
            print("| \(name) | \(readiness.photoCount) | \(text(time)) ms | \(text(await watch.value)) MB |")
        }
        print("\n| Photos that can be copies | Share their size | Time | Longest step |\n|---|---:|---:|---:|")
        for name in ["Many of one size", "All of one size"] {
            if name == "All of one size" { try giveAllTheSameSize(path) }
            let (steps, found) = try findSharedSizes(catalog)
            print("| \(name) | \(found) | \(text(steps.reduce(0, +) / 1_000)) s | \(text(steps.max() ?? 0)) ms |")
        }
    }
}
