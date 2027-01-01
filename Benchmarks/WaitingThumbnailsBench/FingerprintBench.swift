import Foundation
import ChidoriDomain
import ChidoriPersistence
import ChidoriServices

/// Measures how many photos a check reads per second for their fingerprints, and what that costs
/// thumbnails in view (docs/benchmarks/fingerprint-reads.md). The production indexer, catalog,
/// `NASReader` and `ThumbnailService` read from a made-up NAS, which only sleeps.
enum FingerprintBench {
    /// Whether this run measures only that (`just bench-fingerprints`).
    static let isWanted = ProcessInfo.processInfo.environment["CHIDORI_FINGERPRINTS"] != nil
    static let rounds = 3

    static func main() async throws {
        for photos in CheckedPhotos.allCases where photos != .unchanged {
            var rates: [Double] = []
            for _ in 0..<rounds {
                try await withLibrary(photos) { library in
                    let start = ContinuousClock.now
                    try await library.check()
                    rates.append(Double(photos.count) / ((ContinuousClock.now - start) / .seconds(1)))
                }
            }
            rates.sort()
            print(String(
                format: "%@: %.1f a second (%.1f to %.1f)", photos.rawValue,
                rates[rounds / 2], rates[0], rates[rounds - 1]
            ))
        }
        try await measureUnchangedFolder()
        for isChecking in [false, true] {
            try await measureNewWindow(isChecking: isChecking)
        }
        for isChecking in [false, true] {
            try await measureScrolling(isChecking: isChecking)
        }
    }

    /// What looking at files takes that didn't change, as nearly all in a daily check.
    static func measureUnchangedFolder() async throws {
        try await withLibrary(.unchanged) { library in
            library.nas.line.isInstant = true
            var times: [Double] = []
            for _ in 0..<21 {
                let start = ContinuousClock.now
                try await library.check()
                times.append((ContinuousClock.now - start) / .milliseconds(1))
            }
            times.sort()
            print(String(
                format: "%d %@: %.1f ms (%.1f to %.1f)",
                CheckedPhotos.unchanged.count, CheckedPhotos.unchanged.rawValue,
                times[times.count / 2], times[0], times[times.count - 1]
            ))
        }
    }

    /// How long until 100 other photos in view have their thumbnails.
    static func measureNewWindow(isChecking: Bool) async throws {
        var times: [Double] = []
        for _ in 0..<7 {
            try await withLibrary(.labeled) { library in
                let check = Task { isChecking ? try? await library.check() : nil }
                try await Task.sleep(for: .milliseconds(400))
                times += [try await library.timeWindow()]
                check.cancel()
                await check.value
            }
        }
        times.sort()
        print(String(
            format: "A new window%@: %.2f s (%.2f to %.2f)", isChecking ? " beside a check" : " alone",
            times[times.count / 2], times[0], times[times.count - 1]
        ))
    }

    /// The user goes to 100 other photos every 1.6 s, which is just enough to see all of them.
    static func measureScrolling(isChecking: Bool) async throws {
        try await withLibrary(.labeled) { library in
            let check = Task { isChecking ? try? await library.check() : nil }
            try await Task.sleep(for: .milliseconds(400))
            let before = library.nas.hashed.count
            let start = ContinuousClock.now
            var times: [Double] = []
            for number in 1...15 {
                times.append(try await library.timeWindow())
                try await Task.sleep(until: start + .milliseconds(1_600 * number), clock: .continuous)
            }
            let seconds = (ContinuousClock.now - start) / .seconds(1)
            let reads = library.nas.hashed.count - before
            check.cancel()
            await check.value
            times.sort()
            print(String(
                format: "One window after the other%@: %.2f s each (%.2f to %.2f), %.1f fingerprints a second",
                isChecking ? " beside a check" : " alone", times[times.count / 2], times[0], times[times.count - 1],
                Double(reads) / seconds
            ))
        }
    }

    private static func withLibrary(
        _ photos: CheckedPhotos, _ body: (CheckedLibrary) async throws -> Void
    ) async throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("chidori-fingerprint-bench-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let library = try CheckedLibrary(photos, catalogPath: folder.appendingPathComponent("catalog.sqlite").path)
        try await library.prepare()
        try await body(library)
    }
}

/// What the check has to read.
enum CheckedPhotos: String, CaseIterable {
    case labeled = "Labeled photos without a fingerprint"
    case twins = "Labeled twins in a folder"
    /// The details of each are read first.
    case new = "New photos in a folder"
    case unchanged = "unchanged photos in a folder"

    var count: Int {
        switch self {
        case .labeled: 400
        case .twins, .new: 200
        case .unchanged: 10_000
        }
    }
}

/// A NAS that takes 90 ms for a fingerprint alone, and gives at most 45 a second, as the real one
/// gave about 43 with 8 at once.
///
/// `@unchecked Sendable` tells the compiler that `lock` protects what changes.
final class FingerprintNAS: FileSystem, ImageDecoder, VolumeConnection, ContentHasher, @unchecked Sendable {
    let line = SlowNAS()
    let hashed = Times()
    private let lock = NSLock()
    private var files: [FileEntry] = []

    /// Puts these files into the folder.
    func add(_ entries: [FileEntry]) { lock.withLock { files = entries } }

    func listDirectory(atPath path: String) throws -> [FileEntry] {
        line.read()
        return path.hasSuffix("/library") ? [FileEntry(name: "album", kind: .directory)] : lock.withLock { files }
    }
    func entryKind(atPath path: String) throws -> FileEntryKind? { .regularFile }
    func entry(atPath path: String) throws -> FileEntry? {
        FileEntry(name: String(path.split(separator: "/").last ?? ""), kind: .regularFile)
    }
    func openedEntry(atPath path: String, onVolumeAt mountPath: String) throws -> FileEntry? {
        try entry(atPath: path)
    }
    func folderModificationTime(atPath path: String) throws -> Int64? { nil }
    func photoMetadata(atPath path: String) throws -> PhotoMetadata {
        line.read()
        return try PhotoMetadata(captureDate: 1, width: 4_032, height: 3_024, orientation: .up)
    }
    func videoMetadata(atPath path: String, cancellation: ReadCancellation) throws -> VideoMetadata {
        throw ImageDecodingError.unreadable
    }
    func currentMount(of volume: Volume) -> VolumeMount? { VolumeMount(path: "/Volumes/Bench", sessionID: 1) }
    func readFirstBytes(atPath path: String) -> UncachedReadResult {
        line.read()
        return .succeeded
    }
    func quickFingerprint(atPath path: String, size: Int64, modifiedAt: Int64) throws -> ContentFingerprint {
        hashed.add(0)
        line.read(transfer: 0.022, roundTrips: 0.068)
        return try Self.fingerprint(path, size: size)
    }

    /// Follows from the file name.
    static func fingerprint(_ path: String, size: Int64) throws -> ContentFingerprint {
        let name = path.split(separator: "/").last ?? ""
        let number = name.utf8.reduce(UInt64(0)) { $0 &* 31 &+ UInt64($1) }
        return try ContentFingerprint(fileSize: size, sha256: String(format: "%064llx", number))
    }
}

/// One folder with the photos in a catalog of its own, and a window with thumbnails.
final class CheckedLibrary: Sendable {
    let nas = FingerprintNAS()
    private let photos: CheckedPhotos
    private let catalog: CatalogDatabase
    private let indexer: CatalogIndexer
    private let thumbnails: ThumbnailService
    private let lastID = Times()

    init(_ photos: CheckedPhotos, catalogPath: String) throws {
        self.photos = photos
        catalog = try CatalogDatabase(path: catalogPath)
        // As in the app.
        let userWaits = UserWaits()
        indexer = CatalogIndexer(
            store: catalog, writer: catalog, fileSystem: nas, decoder: nas, connection: nas, contentHasher: nas,
            clock: NoClock(), randomSeed: 1, reader: NASReader(makesWayFor: userWaits), eventLog: nil)
        thumbnails = ThumbnailService(
            generator: SleepingGenerator(nas: nas.line, decoding: 0.05),
            fileStore: NoFiles(), cacheIndex: NoIndex(), clock: NoClock(),
            budget: try ThumbnailCacheBudget(highWaterBytes: 1_000, lowWaterBytes: 500),
            reader: NASReader(maxReads: 16, maxThreads: 24), userWaits: userWaits)
    }

    /// Indexes the photos, and labels them if the check is about that.
    func prepare() async throws {
        // Twins share their size and time. All others have their own.
        let files = (0..<photos.count).map { number in
            FileEntry(
                name: "img_\(number + 1_000).jpg", kind: .regularFile,
                fileSize: photos == .twins ? 25_000_000 : 25_000_000 + Int64(number),
                modifiedAt: photos == .twins ? 1_000_000 : 1_000_000 + Int64(number) * 5_000)
        }
        guard let identity = VolumeIdentity(networkServer: "server", share: "share") else { throw BenchError() }
        let root = try catalog.addRootFolder(
            AddRootFolderCommand(volumeIdentity: identity, rootPath: try RelativePath("library")))
        if photos != .new { nas.add(files) }
        nas.line.isInstant = true
        defer { nas.line.isInstant = false }
        let scope = IndexScope.everything
        _ = try catalog.applyIndexScopePlan(scope.plan(rootID: root.id, folders: catalog.folders()), scope: scope)
        _ = try await indexer.runNextJob()
        if photos == .twins || photos == .unchanged {
            var rescan = ScheduledRescan(readingWhatIsLeftAfter: nil)
            try await indexer.rescanScheduledFolders(&rescan)
        }
        if photos == .new {
            nas.add(files)
        } else if photos != .unchanged {
            for folder in try catalog.folders() {
                _ = try catalog.setMediaItemColorLabels(catalog.mediaItems(inFolder: folder.id), label: .red)
            }
        }
    }

    /// Labeled photos are read in the same way by both kinds of checks.
    func check() async throws {
        var rescan = photos == .labeled ? ScheduledRescan(readingWhatIsLeftAfter: nil) : ScheduledRescan()
        try await indexer.rescanScheduledFolders(&rescan)
    }

    /// Asks for the thumbnails of 100 other photos at once. Returns the seconds until all are there.
    func timeWindow() async throws -> Double {
        let start = ContinuousClock.now
        let requests = (0..<100).map { _ in
            let id = Int64(lastID.add(0))
            return Task { [self] in
                _ = try await thumbnails.requestThumbnail(for: ThumbnailRequest(
                    itemID: id, kind: .photo, absolutePath: "/\(id).jpg", mountPath: "/", volumeID: 1,
                    relativePath: RelativePath("\(id).jpg"), fileSize: 1, modifiedAt: 1, editVersion: 0
                ), priority: .visible)
            }
        }
        for request in requests { try await request.value }
        return (ContinuousClock.now - start) / .seconds(1)
    }
}
