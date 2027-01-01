import Foundation
import Testing
import ChidoriDomain
import ChidoriServices

/// What every `VolumeConnection` answers: the mount of the volume, its session ID, and
/// whether a file has bytes, is gone (deleted or empty), or can't be read.
public func assertVolumeConnectionContract(
    mounted: any VolumeConnection,
    unmounted: any VolumeConnection,
    directory: URL,
    mountedAt mountPath: String = "/"
) throws {
    let volume = Volume(id: 1, identity: try #require(VolumeIdentity(networkServer: "nas.local", share: "photos")))
    let mount = try #require(mounted.currentMount(of: volume))
    #expect(mount.path == mountPath)
    // The same mount keeps its session ID.
    #expect(mounted.currentMount(of: volume) == mount)
    #expect(unmounted.currentMount(of: volume) == nil)

    func path(_ name: String) -> String { directory.appendingPathComponent(name).path }
    #expect(mounted.readFirstBytes(atPath: path("photo.jpg")) == .succeeded)
    #expect(mounted.readFirstBytes(atPath: path("deleted.jpg")) == .gone)
    #expect(mounted.readFirstBytes(atPath: path("empty.jpg")) == .gone)
    #expect(mounted.readFirstBytes(atPath: path("locked.jpg")) == .failed)
}
