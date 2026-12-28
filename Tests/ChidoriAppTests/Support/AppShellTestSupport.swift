import Foundation
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

final class FakeFileSystem: FileSystem, @unchecked Sendable {
    private let lock = NSLock()
    private var listing: [String: [FileEntry]]
    private var failures: [String: FileSystemError] = [:]
    private var calls: [String] = []
    private var onMainThread = false
    private var beforeListing: (@Sendable (String) -> Void)?
    private var beforeLookup: (@Sendable (String) -> Void)?

    /// Runs `action` at the start of every listing, with its path.
    func setBeforeListing(_ action: @escaping @Sendable (String) -> Void) {
        lock.withLock { beforeListing = action }
    }

    /// Runs `action` at the start of every lookup of a single name, with its path.
    func setBeforeLookup(_ action: @escaping @Sendable (String) -> Void) {
        lock.withLock { beforeLookup = action }
    }

    init(_ listing: [String: [FileEntry]]) {
        self.listing = listing
    }

    func setListing(_ entries: [FileEntry], at path: String) {
        lock.lock()
        listing[path] = entries
        lock.unlock()
    }

    func listing(at path: String) -> [FileEntry] {
        lock.withLock { listing[path] ?? [] }
    }

    /// Makes every listing of `path` throw `error`; `nil` lets it succeed again.
    func setFailure(_ error: FileSystemError?, at path: String) {
        lock.lock()
        failures[path] = error
        lock.unlock()
    }

    func listDirectory(atPath path: String) throws -> [FileEntry] {
        lock.withLock { beforeListing }?(path)
        lock.lock()
        defer { lock.unlock() }
        calls.append(path)
        onMainThread = onMainThread || Thread.isMainThread
        if let failure = failures[path] {
            throw failure
        }
        if let entries = listing[path] {
            return entries
        }
        // As on the NAS, a folder that only its parent's listing shows is empty.
        switch listedEntry(atPath: path)?.kind {
        case .directory: return []
        case nil: throw FileSystemError.notFound
        default: throw FileSystemError.notDirectory
        }
    }

    /// What the parent's listing shows. Only for use while the lock is held.
    private func listedEntry(atPath path: String) -> FileEntry? {
        let slash = path.lastIndex(of: "/") ?? path.startIndex
        let name = path[path.index(after: slash)...]
        return listing[String(path[..<slash])]?.first { $0.name == name }
    }

    /// Finds what the parent's listing shows, unless listing the path itself
    /// says that it is gone.
    func entryKind(atPath path: String) throws -> FileEntryKind? {
        try entry(atPath: path)?.kind
    }

    func entry(atPath path: String) throws -> FileEntry? {
        lock.withLock { beforeLookup }?(path)
        return lock.withLock {
            onMainThread = onMainThread || Thread.isMainThread
            switch failures[path] {
            case .notFound: return nil
            case .notDirectory:
                let name = String(path.split(separator: "/").last ?? "")
                return FileEntry(name: name, kind: .regularFile)
            default: break
            }
            return listedEntry(atPath: path)
        }
    }

    var listedPaths: [String] {
        lock.lock()
        defer { lock.unlock() }
        return calls
    }

    var listedOnMainThread: Bool {
        lock.lock()
        defer { lock.unlock() }
        return onMainThread
    }

    func resetCalls() {
        lock.lock()
        calls.removeAll()
        lock.unlock()
    }
}

/// Reads photos at once, except between `hold()` and `release()`: then every read
/// waits for the release. Those of a job that the test canceled wait too, so
/// release them at the end of the test.
final class HoldableDecoder: ImageDecoder, @unchecked Sendable {
    private let lock = NSLock()
    private var gate: AppTestGate?

    func hold() {
        lock.withLock { gate = AppTestGate() }
    }

    func release() {
        lock.withLock {
            gate?.open()
            gate = nil
        }
    }

    func photoMetadata(atPath path: String) throws -> PhotoMetadata {
        lock.withLock { gate }?.blockUntilOpen()
        return try PhotoMetadata(captureDate: 100, width: 10, height: 20, orientation: .up)
    }

    func videoMetadata(atPath path: String, cancellation: ReadCancellation) throws -> VideoMetadata {
        throw ImageDecodingError.unreadable
    }
}

struct FakeDecoder: ImageDecoder {
    func photoMetadata(atPath path: String) throws -> PhotoMetadata {
        try PhotoMetadata(captureDate: 100, width: 10, height: 20, orientation: .up)
    }

    func videoMetadata(atPath path: String, cancellation: ReadCancellation) throws -> VideoMetadata {
        throw ImageDecodingError.unreadable
    }
}

struct FakeMountResolver: VolumeMountResolver {
    let path: String?

    func mountPath(for volume: Volume) -> String? {
        path
    }
}

/// A volume that is connected while `mountResolver` finds it.
struct FakeVolumeConnection: VolumeConnection {
    let mountResolver: any VolumeMountResolver

    func currentMount(of volume: Volume) -> VolumeMount? {
        mountResolver.mountPath(for: volume).map { VolumeMount(path: $0, sessionID: 1) }
    }

    func readFirstBytes(atPath path: String) -> UncachedReadResult {
        .succeeded
    }
}

/// Stands for macOS. It reports a change only when the test says so.
final class FakeVolumeMonitor: VolumeMonitor, @unchecked Sendable {
    private final class Observation: Sendable {
        let onChange: @Sendable () -> Void

        init(_ onChange: @escaping @Sendable () -> Void) {
            self.onChange = onChange
        }
    }

    private struct WeakObservation {
        weak var observation: Observation?
    }

    private let lock = NSLock()
    private var observations: [WeakObservation] = []

    func observe(_ onChange: @escaping @Sendable () -> Void) -> any Sendable {
        let observation = Observation(onChange)
        lock.withLock { observations.append(WeakObservation(observation: observation)) }
        return observation
    }

    var isObserved: Bool { lock.withLock { observations.contains { $0.observation != nil } } }

    func reportChange() {
        lock.withLock { observations.compactMap(\.observation) }.forEach { $0.onChange() }
    }
}

/// Stands for macOS, and counts what it is told.
final class FakeWorkActivity: WorkActivity, @unchecked Sendable {
    private final class Activity: Sendable {
        private let onEnd: @Sendable () -> Void

        init(onEnd: @escaping @Sendable () -> Void) { self.onEnd = onEnd }
        deinit { onEnd() }
    }

    private let lock = NSLock()
    private var begun = 0
    private var ended = 0

    func begin() -> any Sendable {
        lock.withLock { begun += 1 }
        return Activity { [self] in lock.withLock { ended += 1 } }
    }

    /// How many activities began, and how many of them have ended.
    var counts: [Int] { lock.withLock { [begun, ended] } }
}

/// Stands for the icon in the Dock, and notes each change of it.
@MainActor
final class FakeDockIcon: DockIcon {
    private(set) var bars: [DockBar?] = []

    func show(_ bar: DockBar?) { bars.append(bar) }
}

extension ContentFingerprint {
    /// This fingerprint for a file of its size. For any other, it fails as
    /// `ContentHasher` requires.
    func forFile(size: Int64) throws -> ContentFingerprint {
        guard fileSize == size else {
            throw ContentHashingError.fileChanged
        }
        return self
    }
}

struct FakeHasher: ContentHasher {
    let fingerprint: ContentFingerprint

    func quickFingerprint(atPath path: String, size: Int64, modifiedAt: Int64) throws -> ContentFingerprint {
        try fingerprint.forFile(size: size)
    }
}

final class CountingHasher: ContentHasher, @unchecked Sendable {
    private let lock = NSLock()
    private let fingerprint: ContentFingerprint
    private var count = 0
    private var mainThreadUse = false

    init(fingerprint: ContentFingerprint) {
        self.fingerprint = fingerprint
    }

    var calls: Int {
        lock.lock()
        defer { lock.unlock() }
        return count
    }

    var ranOnMainThread: Bool {
        lock.lock()
        defer { lock.unlock() }
        return mainThreadUse
    }

    func resetCalls() {
        lock.lock()
        count = 0
        mainThreadUse = false
        lock.unlock()
    }

    private func increment() {
        lock.lock()
        count += 1
        if Thread.isMainThread {
            mainThreadUse = true
        }
        lock.unlock()
    }

    func quickFingerprint(atPath path: String, size: Int64, modifiedAt: Int64) throws -> ContentFingerprint {
        increment()
        return try fingerprint.forFile(size: size)
    }
}

struct FakeClock: CatalogClock {
    let value: Int64

    func awakeTime() -> Duration { .zero }
    func nowMilliseconds() -> Int64 {
        value
    }
}

final class OpenCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    func increment() {
        lock.lock()
        count += 1
        lock.unlock()
    }

    var value: Int {
        lock.lock()
        defer { lock.unlock() }
        return count
    }
}

func makeTemporaryDirectory() throws -> URL {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("chidori-app-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

struct FakeFolderLocationResolver: FolderLocationResolver {
    let outcomes: [String: Result<FolderLocation, FolderLocationError>]

    func location(forFolderAtPath path: String) throws -> FolderLocation {
        guard let outcome = outcomes[path] else {
            throw FolderLocationError.volumeNotMounted
        }
        return try outcome.get()
    }
}

@MainActor
final class FakeFolderPicker: FolderPicker {
    private var urls: [URL?]
    private var multipleURLs: [[URL]]
    private(set) var callCount = 0
    private(set) var multipleCallCount = 0
    private(set) var rootURLs: [URL] = []
    private(set) var sawBusyDuringPicker = false
    var inspectBusy: (() -> Bool)?
    /// What the picker for the backup folder returns, or nil to cancel it.
    var backupFolder: URL?
    private(set) var backupCallCount = 0

    init(_ urls: [URL?] = [], multiple: [[URL]] = []) {
        self.urls = urls
        self.multipleURLs = multiple
    }

    func chooseFolder() -> URL? {
        callCount += 1
        sawBusyDuringPicker = inspectBusy?() ?? false
        guard !urls.isEmpty else {
            return nil
        }
        return urls.removeFirst()
    }

    func chooseBackupFolder() -> URL? {
        backupCallCount += 1
        return backupFolder
    }

    func chooseFolders(inside root: URL) -> [URL] {
        multipleCallCount += 1
        rootURLs.append(root)
        sawBusyDuringPicker = inspectBusy?() ?? false
        guard !multipleURLs.isEmpty else {
            return []
        }
        return multipleURLs.removeFirst()
    }
}

func makeTestEnvironment(
    databaseURL: URL,
    fileSystem: FakeFileSystem = FakeFileSystem([:]),
    decoder: any ImageDecoder = FakeDecoder(),
    mountResolver: any VolumeMountResolver = FakeMountResolver(path: "/Volumes/Test"),
    // Nil for one that is connected while `mountResolver` finds the volume.
    connection: (any VolumeConnection)? = nil,
    slowFolderStore: any SlowFolderStore = EphemeralSlowFolderStore(),
    volumeMonitor: any VolumeMonitor = FakeVolumeMonitor(),
    workActivity: any WorkActivity = FakeWorkActivity(),
    hasher: (any ContentHasher)? = nil,
    // Without it, indexing never makes way, so that nothing a test holds slows it down.
    userWaits: UserWaits? = nil,
    clock: any CatalogClock = FakeClock(value: 1_234),
    folderLocationResolver: any FolderLocationResolver = FakeFolderLocationResolver(outcomes: [:]),
    thumbnailGenerator: any ThumbnailGenerator = FakeThumbnailGenerator(),
    thumbnailDecoder: any ThumbnailDecoder = FakeThumbnailDecoder(),
    // Whether this Mac runs short of memory must not change what a test sees.
    observeMemoryPressure: @escaping @Sendable (@escaping @Sendable () -> Void) -> any Sendable = { _ in 0 },
    thumbnailCacheDirectoryURL: URL? = nil,
    thumbnailBudget: ThumbnailCacheBudget? = nil,
    thumbnailCacheSettingsStore: ThumbnailCacheSettingsStore = .ephemeral(),
    // With a random seed, a test could fail now and then.
    shuffleSettingsStore: ShuffleSettingsStore = .ephemeral(seed: ShuffleSeed(rawValue: 1)),
    catalogBackupSettings: any CatalogBackupSettingsStore = EphemeralCatalogBackupSettingsStore(),
    folderPageSize: Int = 512,
    mediaItemFileProbe: any MediaItemFileProbing = AlwaysPresentMediaFileProbe(),
    mediaItemActionPerformer: any MediaItemActionPerforming = FakeMediaItemActionPerformer()
) throws -> AppEnvironment {
    let fingerprint = try ContentFingerprint(
        fileSize: 100,
        sha256: String(repeating: "a", count: 64)
    )
    let cacheDirectory = thumbnailCacheDirectoryURL
        ?? databaseURL.deletingLastPathComponent().appendingPathComponent(
            "ThumbnailCache",
            isDirectory: true
        )
    return try AppEnvironment.open(
        databaseURL: databaseURL,
        fileSystem: fileSystem,
        decoder: decoder,
        mountResolver: mountResolver,
        connection: connection ?? FakeVolumeConnection(mountResolver: mountResolver),
        volumeMonitor: volumeMonitor,
        workActivity: workActivity,
        contentHasher: hasher ?? FakeHasher(fingerprint: fingerprint),
        // A read that a test holds must not fail after a minute.
        userWaits: userWaits ?? UserWaits(),
        indexingReader: NASReader(timeLimit: .never, makesWayFor: userWaits),
        slowFolderStore: slowFolderStore,
        folderTreeReader: NASReader(maxReads: 4, maxThreads: 16, timeLimit: .never),
        clock: clock,
        folderLocationResolver: folderLocationResolver,
        randomSeed: 7,
        thumbnailGenerator: thumbnailGenerator,
        thumbnailReader: ThumbnailService.makeReader(timeLimit: .never),
        thumbnailDecoder: thumbnailDecoder,
        thumbnailCacheDirectoryURL: cacheDirectory,
        thumbnailBudget: thumbnailBudget,
        thumbnailCacheSettingsStore: thumbnailCacheSettingsStore,
        shuffleSettingsStore: shuffleSettingsStore,
        observeMemoryPressure: observeMemoryPressure,
        folderPageSize: folderPageSize,
        mediaItemFileProbe: mediaItemFileProbe,
        mediaItemActionPerformer: mediaItemActionPerformer,
        catalogBackupSettings: catalogBackupSettings
    )
}

func addLibraryRoot(to environment: AppEnvironment, path: String = "Library") throws {
    let identity = try #require(VolumeIdentity(networkServer: "nas.local", share: "photos"))
    _ = try environment.addRootFolder.execute(
        AddRootFolderCommand(volumeIdentity: identity, rootPath: try RelativePath(path))
    )
}

/// Ends a test that hangs. It says nothing about how fast something should be: a
/// busy Mac can take 30 seconds for what normally takes a few milliseconds. A
/// `.timeLimit` of a test is longer, so that a wait can say first what is missing.
let hangLimit = Duration.seconds(180)

/// The tests that reached the limit. Their other waits end at once, so that one
/// hanging test doesn't use up the time limit of the whole run.
@MainActor private var hangingTests: Set<Test.ID> = []

/// Returns as soon as `condition` is true, however long a busy Mac takes.
///
/// Reaching the limit is a failure of the test, so don't use this to find out that
/// something does not happen. Wait for what comes after it instead.
@MainActor
func waitUntil(
    filePath: String = #filePath,
    sourceLocation: SourceLocation = #_sourceLocation,
    _ condition: @MainActor @escaping () -> Bool
) async {
    let isHanging = Test.current.map { hangingTests.contains($0.id) } ?? false
    // This clock stops while the Mac sleeps.
    let deadline = SuspendingClock.now + (isHanging ? .zero : hangLimit)
    while !condition() {
        // In a canceled task the sleep below would return at once.
        guard SuspendingClock.now < deadline, !Task.isCancelled else {
            if let test = Test.current {
                hangingTests.insert(test.id)
            }
            let code = sourceCode(ofCallAt: sourceLocation.line, in: filePath)
            Issue.record("Gave up waiting: \(code)", sourceLocation: sourceLocation)
            return
        }
        try? await Task.sleep(for: .milliseconds(5))
    }
}

/// The lines of a call from its first one to the end of its closure, as one line.
private func sourceCode(ofCallAt line: Int, in filePath: String) -> String {
    let source = (try? String(contentsOfFile: filePath, encoding: .utf8)) ?? ""
    var code: [String] = []
    var openBraces = 0
    for text in source.components(separatedBy: "\n").dropFirst(line - 1) {
        code.append(text.trimmingCharacters(in: .whitespaces))
        openBraces += text.count(where: { $0 == "{" }) - text.count(where: { $0 == "}" })
        if openBraces <= 0 {
            break
        }
    }
    return code.joined(separator: " ")
}

struct UnexpectedFailure: Error {}

final class MutableMountResolver: VolumeMountResolver, @unchecked Sendable {
    private let lock = NSLock()
    private var path: String?
    private var beforeLookup: (@Sendable () -> Void)?

    init(_ path: String?) {
        self.path = path
    }

    /// Runs `action` at the start of every lookup, for example to block it.
    func setBeforeLookup(_ action: (@Sendable () -> Void)?) {
        lock.withLock { beforeLookup = action }
    }

    func setPath(_ path: String?) {
        lock.lock()
        self.path = path
        lock.unlock()
    }

    func mountPath(for volume: Volume) -> String? {
        lock.withLock { beforeLookup }?()
        return lock.withLock { path }
    }
}

final class FakeThumbnailGenerator: ThumbnailGenerator, @unchecked Sendable {
    private let lock = NSLock()
    private let data: Data
    private var failure: (any Error)?
    private var recordedPaths: [String] = []

    init(data: Data = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x01, 0xFF, 0xD9])) {
        self.data = data
    }

    func setFailure(_ error: (any Error)?) {
        lock.lock()
        failure = error
        lock.unlock()
    }

    private func recordCall(at path: String) -> (data: Data, failure: (any Error)?) {
        lock.lock()
        defer { lock.unlock() }
        recordedPaths.append(path)
        return (data, failure)
    }

    func thumbnailJPEG(
        atPath path: String,
        kind: MediaKind,
        spec: ThumbnailSpec,
        cancellation: ReadCancellation
    ) throws -> Data {
        let recorded = recordCall(at: path)
        if let failure = recorded.failure {
            throw failure
        }
        return recorded.data
    }

    var thumbnailJPEGTestData: Data {
        data
    }

    var callCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return recordedPaths.count
    }

    var requestedPaths: [String] {
        lock.lock()
        defer { lock.unlock() }
        return recordedPaths
    }
}

/// Reads files whose path contains `marker` only after the test opens the gate.
struct SlowPathDecoder: ImageDecoder {
    let marker: String
    let gate = AppTestGate()

    func photoMetadata(atPath path: String) throws -> PhotoMetadata {
        if path.contains(marker) {
            gate.blockUntilOpen()
        }
        return try PhotoMetadata(captureDate: 100, width: 10, height: 20, orientation: .up)
    }

    func videoMetadata(atPath path: String, cancellation: ReadCancellation) throws -> VideoMetadata {
        throw ImageDecodingError.unreadable
    }
}

struct BatchedSlowDecoder: ImageDecoder {
    private let secondBatch = AppTestGate()
    private let slowFile = AppTestGate()

    /// Lets the files whose names start with "b" be read. Until then the folder
    /// stays half indexed, however slow this Mac is.
    func releaseSecondBatch() {
        secondBatch.open()
    }

    /// Also lets slow.jpg be read, which keeps the folder from being finished.
    func releaseAll() {
        secondBatch.open()
        slowFile.open()
    }

    func photoMetadata(atPath path: String) throws -> PhotoMetadata {
        if path.hasSuffix("slow.jpg") {
            slowFile.blockUntilOpen()
        } else if path.contains("/b") {
            secondBatch.blockUntilOpen()
        }
        return try PhotoMetadata(captureDate: 100, width: 10, height: 20, orientation: .up)
    }

    func videoMetadata(atPath path: String, cancellation: ReadCancellation) throws -> VideoMetadata {
        throw ImageDecodingError.unreadable
    }
}

