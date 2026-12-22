// Covers the connection check's reads in features/indexing/nas-outages.feature.
import Foundation
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriFileSystem

private struct FixedMountResolver: VolumeMountResolver {
    let path: String?

    func mountPath(for volume: Volume) -> String? { path }
}

private struct FakeVolumeConnection: VolumeConnection {
    let mount: VolumeMount?
    let results: [String: UncachedReadResult]

    func currentMount(of volume: Volume) async throws -> VolumeMount? {
        try Task.checkCancellation()
        return mount
    }

    func readFirstBytes(atPath path: String) async throws -> UncachedReadResult {
        try Task.checkCancellation()
        return results[path] ?? .gone
    }
}

private func makeVolume() throws -> Volume {
    Volume(id: 1, identity: try #require(VolumeIdentity(networkServer: "nas.local", share: "photos")))
}

private func makeDirectory() throws -> URL {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("chidori-connection-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

private func assertVolumeConnectionContract(
    mounted: any VolumeConnection,
    unmounted: any VolumeConnection,
    directory: URL
) async throws {
    let volume = try makeVolume()
    let mount = try #require(try await mounted.currentMount(of: volume))
    #expect(mount.path == "/")
    // The same mount keeps its session ID.
    #expect(try await mounted.currentMount(of: volume) == mount)
    #expect(try await unmounted.currentMount(of: volume) == nil)

    func path(_ name: String) -> String { directory.appendingPathComponent(name).path }
    #expect(try await mounted.readFirstBytes(atPath: path("photo.jpg")) == .succeeded)
    #expect(try await mounted.readFirstBytes(atPath: path("deleted.jpg")) == .gone)
    #expect(try await mounted.readFirstBytes(atPath: path("empty.jpg")) == .gone)
    #expect(try await mounted.readFirstBytes(atPath: path("locked.jpg")) == .failed)

    let canceled = Task {
        while !Task.isCancelled {
            await Task.yield()
        }
        return try await mounted.readFirstBytes(atPath: path("photo.jpg"))
    }
    canceled.cancel()
    await #expect(throws: CancellationError.self) { try await canceled.value }
}

@Test func fakeVolumeConnectionSatisfiesTheContract() async throws {
    let directory = URL(fileURLWithPath: "/fake", isDirectory: true)
    let results: [String: UncachedReadResult] = [
        "/fake/photo.jpg": .succeeded,
        "/fake/locked.jpg": .failed,
    ]
    try await assertVolumeConnectionContract(
        mounted: FakeVolumeConnection(mount: VolumeMount(path: "/", sessionID: 7), results: results),
        unmounted: FakeVolumeConnection(mount: nil, results: results),
        directory: directory
    )
}

@Test func systemVolumeConnectionSatisfiesTheContract() async throws {
    let directory = try makeDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    // Shorter than one read, which must accept fewer bytes than it asked for.
    try Data(repeating: 1, count: 100).write(to: directory.appendingPathComponent("photo.jpg"))
    try Data().write(to: directory.appendingPathComponent("empty.jpg"))
    let locked = directory.appendingPathComponent("locked.jpg")
    try Data([1]).write(to: locked)
    try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: locked.path)

    try await assertVolumeConnectionContract(
        mounted: SystemVolumeConnection(mountResolver: FixedMountResolver(path: "/")),
        unmounted: SystemVolumeConnection(mountResolver: FixedMountResolver(path: nil)),
        directory: directory
    )
}

@Test func folderThatIsNotAMountHasNoSession() throws {
    let directory = try makeDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    // The mount path can still exist after the share is gone (decision 0016).
    #expect(SystemVolumeConnection.sessionID(ofMountAt: directory.path) == nil)
    #expect(SystemVolumeConnection.sessionID(ofMountAt: "/") != nil)
}

/// Blocks a read until the test ends, like a stalled NAS.
private final class Stall: @unchecked Sendable {
    private let semaphore = DispatchSemaphore(value: 0)
    private let started = AsyncStream<Void>.makeStream()

    /// Set by the read, before `started` announces it.
    private(set) var ranOnMainThread = false

    func read(_ path: String) -> UncachedReadResult {
        ranOnMainThread = Thread.isMainThread
        started.continuation.yield()
        semaphore.wait()
        return .succeeded
    }

    func waitUntilStarted() async {
        for await _ in started.stream {
            return
        }
    }

    func end() { semaphore.signal() }
}

@Test(.timeLimit(.minutes(1)))
func stalledReadFailsAfterTheTimeLimit() async throws {
    let stall = Stall()
    defer { stall.end() }
    let connection = SystemVolumeConnection(
        mountResolver: FixedMountResolver(path: "/"),
        timeLimit: .milliseconds(20),
        read: stall.read
    )
    #expect(try await connection.readFirstBytes(atPath: "/photo.jpg") == .failed)
}

@MainActor
@Test(.timeLimit(.minutes(1)))
func cancelingEndsTheWaitForAStalledRead() async throws {
    let stall = Stall()
    defer { stall.end() }
    let connection = SystemVolumeConnection(
        mountResolver: FixedMountResolver(path: "/"),
        timeLimit: .seconds(3_600),
        read: stall.read
    )
    let check = Task { try await connection.readFirstBytes(atPath: "/photo.jpg") }
    await stall.waitUntilStarted()
    #expect(!stall.ranOnMainThread)
    check.cancel()
    await #expect(throws: CancellationError.self) { try await check.value }

    // A blocked call doesn't hold up the next one.
    #expect(try await connection.currentMount(of: try makeVolume()) != nil)
}
