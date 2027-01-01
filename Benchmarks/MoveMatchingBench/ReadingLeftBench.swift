import Foundation
import GRDB
import Synchronization
import ChidoriDomain
import ChidoriServices
import ChidoriPersistence

// Benchmark of what comes between the last photo that one part of reading what is left reads for its
// fingerprint, and the first one of the next part (#1053): matching, telling the window, the pause, and finding
// out what to read next. The pauses aren't waited for, only added. The made-up NAS answers at once and counts
// what it is asked, because on a real one each lookup takes time too.
//
// The library has 3,500,000 photos in 48,000 folders. A quarter has a label, and two million have no fingerprint.
// Their sizes are spread like those of real photos, so some are shared by chance. Every 20th photo is a copy of
// another one, half of them of a labeled one.
//
// It measures twice: at first, hundreds of thousands of file sizes have to wait for an unread photo. Later, only
// photos are left whose size no other one has.

private let photoCount: Int64 = 3_500_000
private let folderCount: Int64 = 48_000
/// How many parts of reading it measures each time. Saving 50,000 fingerprints takes minutes.
private let partCount = 2
private let time: Int64 = 1_100_000_000_000

private struct WrongResult: Error {
    let reason: String
}

/// The photo with the number `n`. The SQL in `fill` says the same.
private struct MadeUpPhoto {
    let n: Int64
    /// The number of the photo that it is a copy of, or its own.
    private var content: Int64 { n % 40 == 0 ? n - 3 : n % 40 == 20 ? n - 1 : n }
    var size: Int64 { 3_000_000 + content * 2_654_435_761 % 8_000_000 }
    var modifiedAt: Int64 { time + n * 1_000 }
    var entry: FileEntry {
        FileEntry(name: "img_\(n).jpg", kind: .regularFile, fileSize: size, modifiedAt: modifiedAt)
    }
    var fingerprint: ContentFingerprint {
        get throws {
            let digest = String(format: "%032lld", content).utf8.map { String(format: "%02x", $0) }.joined()
            return try ContentFingerprint(fileSize: size, sha256: digest)
        }
    }

    init(n: Int64) { self.n = n }

    init?(path: String) {
        guard let name = path.split(separator: "/").last, name.hasPrefix("img_"),
              let n = Int64(name.dropFirst(4).dropLast(4)) else { return nil }
        self.n = n
    }

    static let contentSQL = "CASE n % 40 WHEN 0 THEN n - 3 WHEN 20 THEN n - 1 ELSE n END"
}

/// Has every photo where the catalog says, and remembers when it was asked for a fingerprint.
private final class FullNAS: FileSystem, ImageDecoder, VolumeConnection, ContentHasher, Sendable {
    struct Reads {
        var first: ContinuousClock.Instant?
        var last: ContinuousClock.Instant?
        var count = 0
        /// Names that were looked up since the last fingerprint.
        var lookups = 0
    }

    private let reads = Mutex(Reads())

    func takeReads() -> Reads {
        reads.withLock {
            defer { $0 = Reads() }
            return $0
        }
    }

    func listDirectory(atPath path: String) throws -> [FileEntry] {
        guard let album = path.split(separator: " ").last.flatMap({ Int64($0) }) else {
            return (2...folderCount).map { FileEntry(name: "album \($0)", kind: .directory) }
        }
        var entries: [FileEntry] = []
        for n in stride(from: album - 2, through: photoCount, by: Int(folderCount - 1)) where n > 0 {
            entries.append(MadeUpPhoto(n: n).entry)
        }
        return entries.sorted { $0.name < $1.name }
    }

    func entryKind(atPath path: String) throws -> FileEntryKind? { try entry(atPath: path)?.kind }

    func entry(atPath path: String) throws -> FileEntry? {
        guard let photo = MadeUpPhoto(path: path) else { return FileEntry(name: "folder", kind: .directory) }
        reads.withLock { $0.lookups += 1 }
        return photo.entry
    }

    func openedEntry(atPath path: String, onVolumeAt mountPath: String) throws -> FileEntry? {
        try entry(atPath: path)
    }

    func folderModificationTime(atPath path: String) throws -> Int64? { time }
    func photoMetadata(atPath path: String) throws -> PhotoMetadata { throw ImageDecodingError.unreadable }
    func videoMetadata(atPath path: String, cancellation: ReadCancellation) throws -> VideoMetadata { throw ImageDecodingError.unreadable }
    func currentMount(of volume: Volume) -> VolumeMount? { VolumeMount(path: "/Volumes/Bench", sessionID: 1) }
    func readFirstBytes(atPath path: String) -> UncachedReadResult { .succeeded }

    func quickFingerprint(atPath path: String, size: Int64, modifiedAt: Int64) throws -> ContentFingerprint {
        guard let photo = MadeUpPhoto(path: path) else { throw ContentHashingError.notFound }
        let now = ContinuousClock().now
        reads.withLock {
            if $0.first == nil { $0.first = now }
            $0.last = now
            $0.count += 1
            $0.lookups = 0
        }
        return try photo.fingerprint
    }
}

private func fill(_ path: String) throws {
    let catalog = try CatalogDatabase(path: path)
    guard let identity = VolumeIdentity(networkServer: "server", share: "share") else {
        throw WrongResult(reason: "The volume has no identity.")
    }
    let root = try catalog.addRootFolder(
        AddRootFolderCommand(volumeIdentity: identity, rootPath: RelativePath("library")))
    let queue = try DatabaseQueue(path: path)
    let now = SystemCatalogClock().nowMilliseconds()
    try queue.write { db in
        // The folders were checked between an hour and four days ago.
        try db.execute(sql: """
            WITH RECURSIVE numbers(n) AS (SELECT 2 UNION ALL SELECT n + 1 FROM numbers WHERE n < \(folderCount))
            INSERT INTO folders (id, volume_id, parent_id, display_name, display_path, canonical_key,
                index_state, last_checked_at, listed_modified_at)
            SELECT n, \(root.volumeID), \(root.id), 'album ' || n, 'library/album ' || n, 'library/album ' || n,
                'indexed', \(now) - 3600000 * (1 + n % 96), \(time)
            FROM numbers;

            WITH RECURSIVE numbers(n) AS (SELECT 1 UNION ALL SELECT n + 1 FROM numbers WHERE n < \(photoCount)),
            photos AS (SELECT n, \(MadeUpPhoto.contentSQL) AS content FROM numbers)
            INSERT INTO media_items (id, folder_id, kind, display_name, canonical_name, capture_date, width, height,
                file_size, modified_at, date_added, color_label, quick_hash, is_provisional)
            SELECT n, 2 + n % \(folderCount - 1), 'photo', 'img_' || n || '.jpg', 'img_' || n || '.jpg',
                \(time) + n * 1000, 4000 + content % 5, 3000, 3000000 + content * 2654435761 % 8000000,
                \(time) + n * 1000, 1, CASE WHEN n % 4 = 1 THEN 'red' END,
                CASE WHEN n % 4 = 1 OR n % 6 = 0 THEN CAST(printf('%032d', content) AS BLOB) END, 1
            FROM photos;
            """)
    }
    try queue.writeWithoutTransaction { _ = try $0.checkpoint(.truncate) }
    try queue.close()
}

/// Gives a fingerprint to all photos whose size another one has, as after some weeks.
private func readSharedSizes(_ path: String) throws {
    let queue = try DatabaseQueue(path: path)
    try queue.write { db in
        try db.execute(sql: """
            UPDATE media_items AS item SET quick_hash =
                (SELECT CAST(printf('%032d', \(MadeUpPhoto.contentSQL)) AS BLOB) FROM (SELECT item.id AS n))
            WHERE quick_hash IS NULL AND file_size IN
                (SELECT file_size FROM media_items GROUP BY file_size HAVING count(*) > 1)
            """)
    }
    try queue.close()
}

private func count(_ condition: String, in path: String) throws -> Int {
    try DatabaseQueue(path: path).read { db in
        try Int.fetchOne(db, sql: "SELECT count(*) FROM media_items WHERE \(condition)") ?? 0
    }
}

/// Lets chidori look for due checks as in the app, and prints what came between two parts of reading.
private func measureParts(_ indexer: CatalogIndexer, _ catalog: CatalogDatabase, _ nas: FullNAS) async {
    let clock = ContinuousClock()
    let checks = ChangeChecks(
        store: catalog, indexer: indexer, clock: SystemCatalogClock(),
        pauseBeforeContinuing: { try await Task.sleep(for: ChangeChecks.pauseLength) }, report: { _ in })
    // The first pause is before the check of all folders, and the next one after it.
    let state = Mutex((pauses: 0, pauseStart: clock.now))
    print("| Read | Finding what to read | Reading | Matching at the end | Names looked up | Pause after it |")
    print("|---:|---:|---:|---:|---:|---:|")
    await ChangeChecks.runWhenDue({ checks }, if: { true }, pause: { length in
        let reads = nas.takeReads()
        let now = clock.now
        try state.withLock {
            if $0.pauses > 1, let first = reads.first, let last = reads.last {
                func text(_ duration: Duration) -> String { String(format: "%.1f s", duration / .seconds(1)) }
                print("| \(reads.count) | \(text(first - $0.pauseStart)) | \(text(last - first)) |",
                      "\(text(now - last)) | \(reads.lookups) | \(text(length)) |")
                // Otherwise nobody sees it before the end, which is many minutes later.
                fflush(nil)
            }
            $0.pauses += 1
            $0.pauseStart = now
            if $0.pauses == partCount + 2 { throw CancellationError() }
        }
    })
}

func measureReadingLeft(in directory: URL) async throws {
    let path = directory.appendingPathComponent("left.sqlite").path
    try fill(path)
    let catalog = try CatalogDatabase(path: path)
    let nas = FullNAS()
    for name in ["At first", "Once only sizes are left that no other photo has"] {
        if name != "At first" { try readSharedSizes(path) }
        // Its own indexer, as after opening chidori. The check of all folders comes first and isn't shown.
        let indexer = CatalogIndexer(
            store: catalog, writer: catalog, fileSystem: nas, decoder: nas, connection: nas,
            contentHasher: nas, clock: SystemCatalogClock(), randomSeed: 7, eventLog: nil)
        let left = try count("quick_hash IS NULL", in: path)
        print("\n\(name): \(left) of \(photoCount) photos without a fingerprint\n")
        await measureParts(indexer, catalog, nas)
        let read = left - (try count("quick_hash IS NULL", in: path))
        guard read == partCount * ScheduledRescan.defaultHashingLimit, try count("is_missing = 1", in: path) == 0 else {
            throw WrongResult(reason: "\(read) photos were read, or some are missing.")
        }
    }
}
