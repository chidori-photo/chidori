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

    func currentMount(of volume: Volume) -> VolumeMount? {
        mount
    }

    func readFirstBytes(atPath path: String) -> UncachedReadResult {
        results[path] ?? .gone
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
) throws {
    let volume = try makeVolume()
    let mount = try #require(mounted.currentMount(of: volume))
    #expect(mount.path == "/")
    // The same mount keeps its session ID.
    #expect(mounted.currentMount(of: volume) == mount)
    #expect(unmounted.currentMount(of: volume) == nil)

    func path(_ name: String) -> String { directory.appendingPathComponent(name).path }
    #expect(mounted.readFirstBytes(atPath: path("photo.jpg")) == .succeeded)
    #expect(mounted.readFirstBytes(atPath: path("deleted.jpg")) == .gone)
    #expect(mounted.readFirstBytes(atPath: path("empty.jpg")) == .gone)
    #expect(mounted.readFirstBytes(atPath: path("locked.jpg")) == .failed)
}

@Test func fakeVolumeConnectionSatisfiesTheContract() throws {
    let directory = URL(fileURLWithPath: "/fake", isDirectory: true)
    let results: [String: UncachedReadResult] = [
        "/fake/photo.jpg": .succeeded,
        "/fake/locked.jpg": .failed,
    ]
    try assertVolumeConnectionContract(
        mounted: FakeVolumeConnection(mount: VolumeMount(path: "/", sessionID: 7), results: results),
        unmounted: FakeVolumeConnection(mount: nil, results: results),
        directory: directory
    )
}

@Test func systemVolumeConnectionSatisfiesTheContract() throws {
    let directory = try makeDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    // Shorter than one read, which must accept fewer bytes than it asked for.
    try Data(repeating: 1, count: 100).write(to: directory.appendingPathComponent("photo.jpg"))
    try Data().write(to: directory.appendingPathComponent("empty.jpg"))
    let locked = directory.appendingPathComponent("locked.jpg")
    try Data([1]).write(to: locked)
    try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: locked.path)

    try assertVolumeConnectionContract(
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
