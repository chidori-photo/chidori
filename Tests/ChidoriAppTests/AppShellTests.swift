import Foundation
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

private final class FakeFileSystem: FileSystem, @unchecked Sendable {
    private let lock = NSLock()
    private let listing: [String: [FileEntry]]
    private var calls: [String] = []

    init(_ listing: [String: [FileEntry]]) {
        self.listing = listing
    }

    func listDirectory(atPath path: String) throws -> [FileEntry] {
        lock.lock()
        defer { lock.unlock() }
        calls.append(path)
        return listing[path] ?? []
    }

    var listedPaths: [String] {
        lock.lock()
        defer { lock.unlock() }
        return calls
    }
}

private struct FakeDecoder: ImageDecoder {
    func photoMetadata(atPath path: String) async throws -> PhotoMetadata {
        try PhotoMetadata(captureDate: 100, width: 10, height: 20, orientation: .up)
    }

    func videoMetadata(atPath path: String) async throws -> VideoMetadata {
        throw ImageDecodingError.unreadable
    }
}

private struct FakeMountResolver: VolumeMountResolver {
    let path: String?

    func mountPath(for volume: Volume) -> String? {
        path
    }
}

private struct FakeHasher: ContentHasher {
    let fingerprint: ContentFingerprint

    func quickFingerprint(atPath path: String) async throws -> ContentFingerprint {
        fingerprint
    }
}

private struct FakeClock: CatalogClock {
    let value: Int64

    func nowMilliseconds() -> Int64 {
        value
    }
}

private final class OpenCounter: @unchecked Sendable {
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

private func makeTemporaryDirectory() throws -> URL {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("chidori-app-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

private func makeTestEnvironment(
    databaseURL: URL,
    fileSystem: FakeFileSystem = FakeFileSystem([:]),
    hasher: FakeHasher? = nil
) throws -> AppEnvironment {
    let fingerprint = try ContentFingerprint(
        fileSize: 100,
        sha256: String(repeating: "a", count: 64)
    )
    return try AppEnvironment.open(
        databaseURL: databaseURL,
        fileSystem: fileSystem,
        decoder: FakeDecoder(),
        mountResolver: FakeMountResolver(path: "/Volumes/Test"),
        contentHasher: hasher ?? FakeHasher(fingerprint: fingerprint),
        clock: FakeClock(value: 1_234),
        randomSeed: 7
    )
}

@Test func catalogLocationPointsInsideApplicationSupport() throws {
    let base = URL(
        fileURLWithPath: "/Users/example/Library/Application Support",
        isDirectory: true
    )
    let url = AppCatalogLocation.databaseURL(in: base)
    #expect(url.path == "/Users/example/Library/Application Support/Chidori/catalog.sqlite")
    let defaultURL = try AppCatalogLocation.defaultDatabaseURL()
    #expect(defaultURL.path.hasSuffix("/Library/Application Support/Chidori/catalog.sqlite"))
}

@Test func openCreatesCatalogAndWiresServicesAdapters() async throws {
    let directory = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let databaseURL = directory.appendingPathComponent("Chidori/catalog.sqlite")
    let fileSystem = FakeFileSystem([
        "/Volumes/Test/Library": [
            FileEntry(name: "photo.jpg", kind: .regularFile, fileSize: 100, modifiedAt: 1_000),
        ],
    ])
    let fingerprint = try ContentFingerprint(
        fileSize: 100,
        sha256: String(repeating: "b", count: 64)
    )
    let hasher = FakeHasher(fingerprint: fingerprint)
    let environment = try makeTestEnvironment(
        databaseURL: databaseURL,
        fileSystem: fileSystem,
        hasher: hasher
    )

    #expect(FileManager.default.fileExists(atPath: databaseURL.deletingLastPathComponent().path))
    #expect(FileManager.default.fileExists(atPath: databaseURL.path))

    let identity = try #require(VolumeIdentity(networkServer: "nas.local", share: "photos"))
    let root = try environment.addRootFolder.execute(
        AddRootFolderCommand(volumeIdentity: identity, rootPath: try RelativePath("Library"))
    )
    #expect(root.indexState == .notIndexed)

    let coverageBefore = try environment.getIndexCoverage.execute()
    #expect(coverageBefore.indexedFolderCount == 0)
    #expect(coverageBefore.notIndexedFolderCount == 1)
    #expect(coverageBefore.activeJob == nil)

    let status = try environment.getVolumeStatus.execute()
    #expect(status.availability == .available)
    #expect(status.identity == identity)

    let plan = try environment.chooseIndexScope.execute(.everything)
    #expect(plan.coveredFolderIDs == [root.id])
    let report = try #require(try await environment.indexer.runNextJob())
    #expect(report.processedFolderCount == 1)
    #expect(report.indexedMediaCount == 1)

    let media = try environment.catalogStore.mediaItems(inFolder: root.id)
    #expect(media.count == 1)
    #expect(media[0].dateAdded == 1_234)
    #expect(media[0].contentFingerprint == nil)
    let coverageAfter = try environment.getIndexCoverage.execute()
    #expect(coverageAfter.indexedFolderCount == 1)
    #expect(coverageAfter.activeJob == nil)

    let rescan = try await environment.indexer.rescanFolder(root.id, policy: .scheduled)
    #expect(rescan.adoptedRenameMoveCount == 0)
    let rescanned = try environment.catalogStore.mediaItems(inFolder: root.id)
    #expect(rescanned.first?.contentFingerprint == fingerprint)
    #expect(!fileSystem.listedPaths.isEmpty)
    #expect(fileSystem.listedPaths.allSatisfy { $0 == "/Volumes/Test/Library" })
}

@Test func openMapsDirectoryAndCatalogFailuresToStartupErrors() throws {
    let directory = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }

    let blocker = directory.appendingPathComponent("not-a-directory")
    try Data("x".utf8).write(to: blocker)
    let blockedDatabaseURL = blocker.appendingPathComponent("catalog.sqlite")
    #expect(throws: AppStartupError.catalogDirectoryUnavailable) {
        _ = try AppEnvironment.open(databaseURL: blockedDatabaseURL)
    }

    let directoryAsDatabase = directory.appendingPathComponent("existing-directory", isDirectory: true)
    try FileManager.default.createDirectory(at: directoryAsDatabase, withIntermediateDirectories: true)
    #expect(throws: AppStartupError.catalogOpenFailed) {
        _ = try AppEnvironment.open(databaseURL: directoryAsDatabase)
    }
}

private struct UnexpectedFailure: Error {}

@MainActor
@Test func appModelStartsOnceAndReportsReadyOrFailure() async throws {
    let failing = AppModel(openEnvironment: { throw AppStartupError.catalogOpenFailed })
    guard case .opening = failing.phase else {
        Issue.record("expected opening before start")
        return
    }
    await failing.start()
    guard case .failed(.catalogOpenFailed) = failing.phase else {
        Issue.record("expected catalogOpenFailed after failed start")
        return
    }

    let unexpected = AppModel(openEnvironment: { throw UnexpectedFailure() })
    await unexpected.start()
    guard case .failed(.unexpected) = unexpected.phase else {
        Issue.record("expected unexpected error mapping")
        return
    }

    let directory = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let environment = try makeTestEnvironment(
        databaseURL: directory.appendingPathComponent("Chidori/catalog.sqlite")
    )
    let counter = OpenCounter()
    let ready = AppModel(openEnvironment: {
        counter.increment()
        return environment
    })
    await ready.start()
    guard case .ready = ready.phase else {
        Issue.record("expected ready after successful start")
        return
    }
    await ready.start()
    #expect(counter.value == 1)
}
