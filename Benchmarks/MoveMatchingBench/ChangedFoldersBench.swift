import Foundation
import GRDB
import LibraryShape
import ChidoriDomain
import ChidoriServices
import ChidoriPersistence

// Benchmark of a check of all folders that lists only those that changed (#638), with 40,000 made-up
// folders. The NAS answers at once, so this shows what chidori itself needs for that. The time that the NAS
// needs is in docs/benchmarks/folder-times.md.
//
// It fails if the check lists other folders than those that changed and the part whose turn it is.

private let changedCount = 10
private let hour: Int64 = 60 * 60 * 1_000
private let checkTime: Int64 = 1_800_000_000_000
private let oldTime = checkTime - 1_000 * hour

private struct WrongResult: Error {
    let reason: String
}

private struct FixedClock: CatalogClock {
    func nowMilliseconds() -> Int64 { checkTime }
    func awakeTime() -> Duration { SystemCatalogClock().awakeTime() }
    func wait(for duration: Duration) async throws { try await SystemCatalogClock().wait(for: duration) }
}

/// Has the folders in memory. Each changed one has a new photo.
private final class FolderNAS: FileSystem, ImageDecoder, VolumeConnection, ContentHasher, @unchecked Sendable {
    private let subfolders: [String: [FileEntry]]
    private let changed: Set<String>
    private let lock = NSLock()
    private var listed: [String] = []

    init(_ folders: [LibraryFolders.Folder], changed: Set<String>) {
        let paths = Dictionary(uniqueKeysWithValues: folders.map { ($0.id, $0.path.displayPath) })
        var subfolders = Dictionary(uniqueKeysWithValues: folders.map { ($0.path.displayPath, [FileEntry]()) })
        for folder in folders {
            guard let parent = folder.parentID.flatMap({ paths[$0] }) else { continue }
            subfolders[parent, default: []].append(FileEntry(name: folder.name, kind: .directory))
        }
        self.subfolders = subfolders
        self.changed = changed
    }

    private func name(_ path: String) -> String { String(path.dropFirst("/Volumes/Bench/".count)) }

    func takeListed() -> [String] {
        lock.withLock {
            defer { listed = [] }
            return listed
        }
    }

    func listDirectory(atPath path: String) throws -> [FileEntry] {
        let name = name(path)
        guard let entries = subfolders[name] else { throw FileSystemError.notFound }
        lock.withLock { listed.append(name) }
        guard changed.contains(name) else { return entries }
        return entries + [FileEntry(name: "new.jpg", kind: .regularFile, fileSize: 1_000, modifiedAt: oldTime)]
    }

    func entryKind(atPath path: String) throws -> FileEntryKind? {
        subfolders[name(path)] == nil ? nil : .directory
    }

    func entry(atPath path: String) throws -> FileEntry? {
        try entryKind(atPath: path).map { FileEntry(name: String(path.split(separator: "/").last ?? ""), kind: $0) }
    }

    func openedEntry(atPath path: String, onVolumeAt mountPath: String) throws -> FileEntry? {
        try entry(atPath: path)
    }

    func folderModificationTime(atPath path: String) throws -> Int64? {
        let name = name(path)
        guard subfolders[name] != nil else { throw FileSystemError.notFound }
        return changed.contains(name) ? checkTime - hour : oldTime
    }

    func photoMetadata(atPath path: String) throws -> PhotoMetadata { try PhotoMetadata() }
    func videoMetadata(atPath path: String, cancellation: ReadCancellation) throws -> VideoMetadata {
        throw ImageDecodingError.unreadable
    }
    func currentMount(of volume: Volume) -> VolumeMount? { VolumeMount(path: "/Volumes/Bench", sessionID: 1) }
    func readFirstBytes(atPath path: String) -> UncachedReadResult { .succeeded }
    func quickFingerprint(atPath path: String, size: Int64, modifiedAt: Int64) throws -> ContentFingerprint {
        try ContentFingerprint(fileSize: size, sha256: String(repeating: "a", count: 64))
    }
}

/// - Parameter hasTimes: Whether earlier checks have stored the times of the folders. They listed a part of
///   them every 4 hours.
private func fill(_ path: String, with folders: [LibraryFolders.Folder], hasTimes: Bool) throws {
    let catalog = try CatalogDatabase(path: path)
    guard let identity = VolumeIdentity(networkServer: "server", share: "share") else {
        throw WrongResult(reason: "The volume has no identity.")
    }
    let root = try catalog.addRootFolder(
        AddRootFolderCommand(volumeIdentity: identity, rootPath: folders[0].path))
    let queue = try DatabaseQueue(path: path)
    try queue.write { db in
        for folder in folders.dropFirst() {
            try db.execute(
                sql: """
                    INSERT INTO folders (id, volume_id, parent_id, display_name, display_path, canonical_key, index_state)
                    VALUES (?, ?, ?, ?, ?, ?, 'notIndexed')
                    """,
                arguments: [
                    folder.id, root.volumeID, folder.parentID, folder.name, folder.path.displayPath,
                    folder.path.canonicalKey,
                ])
        }
        try db.execute(
            sql: """
                UPDATE folders SET index_state = 'indexed', subfolders_known = 1,
                    last_checked_at = ? - (1 + id % 36) * ?, listed_modified_at = ?
                """,
            arguments: [checkTime, 4 * hour, hasTimes ? oldTime : nil])
        try db.execute(
            sql: "UPDATE volumes SET last_rescan_at = ?, last_full_rescan_at = ?", arguments: [checkTime - 4 * hour, checkTime - 4 * hour])
    }
    try queue.close()
}

func measureChangedFolders(in directory: URL) async throws {
    guard let shape = LibraryShape(changing: "") else { throw WrongResult(reason: "There is no usual shape.") }
    var library = shape
    library.folderCount = 40_000
    let folders = try LibraryFolders(library).folders
    let distance = folders.count / changedCount
    let changed = Set((0..<changedCount).map { folders[$0 * distance + distance / 2].path.displayPath })
    print("\n\(library)\n\(changedCount) of them changed\n")
    print("| Check of all folders | Listed | Until the changes are there | Until it is over | Longest step |",
          "Reading all folders from the catalog | Most memory |")
    print("|---|---:|---:|---:|---:|---:|---:|")
    // A sixth of all folders each day. This check comes 4 hours after the last one.
    let part = (folders.count * 4 + 6 * 24 - 1) / (6 * 24)
    for hasTimes in [true, false] {
        let path = directory.appendingPathComponent("folders-\(hasTimes).sqlite").path
        try fill(path, with: folders, hasTimes: hasTimes)
        let catalog = try CatalogDatabase(path: path)
        let nas = FolderNAS(folders, changed: changed)
        let indexer = CatalogIndexer(
            store: catalog, writer: catalog, fileSystem: nas, decoder: nas, connection: nas,
            contentHasher: nas, clock: FixedClock(), randomSeed: 7, eventLog: nil)
        let readStart = ContinuousClock().now
        _ = try catalog.folders()
        let readTime = (ContinuousClock().now - readStart) / .milliseconds(1)
        let start = ContinuousClock().now
        let first = NSLock()
        nonisolated(unsafe) var untilChanges = 0.0
        let measurement = try await measureSteps(of: indexer) {
            var rescan = ScheduledRescan()
            try await indexer.checkChangedFolders(&rescan)
            first.withLock { untilChanges = (ContinuousClock().now - start) / .seconds(1) }
            try await indexer.rescanScheduledFolders(&rescan)
        }
        let listed = nas.takeListed()
        let expected = hasTimes ? changedCount + part : folders.count
        guard listed.count == expected, Set(listed).count == expected, changed.isSubset(of: listed) else {
            throw WrongResult(reason: "\(listed.count) folders were listed instead of \(expected).")
        }
        let newCount = try await catalog.itemCount()
        guard newCount == changedCount else {
            throw WrongResult(reason: "\(newCount) new photos were found instead of \(changedCount).")
        }
        print("| \(hasTimes ? "Times are stored" : "First one after the update") | \(listed.count) |",
              "\(String(format: "%.2f", first.withLock { untilChanges })) s |",
              "\(String(format: "%.2f", measurement.total)) s |",
              "\(String(format: "%.1f", measurement.longestStep)) ms |",
              "\(String(format: "%.1f", readTime)) ms | \(String(format: "%.1f", measurement.peakMemory)) MB |")
    }
}

private extension CatalogDatabase {
    func itemCount() async throws -> Int {
        try folders().reduce(0) { try $0 + mediaItems(inFolder: $1.id).count }
    }
}
