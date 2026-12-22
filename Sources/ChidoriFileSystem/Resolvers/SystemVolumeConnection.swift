import Dispatch
import ChidoriDomain
import ChidoriServices

/// Stub: nothing checks the connection yet.
public struct SystemVolumeConnection: VolumeConnection, Sendable {
    private let read: @Sendable (String) -> UncachedReadResult

    public init(mountResolver: any VolumeMountResolver = SystemVolumeMountResolver()) {
        self.init(mountResolver: mountResolver, timeLimit: .seconds(60), read: { _ in .failed })
    }

    init(
        mountResolver: any VolumeMountResolver,
        timeLimit: DispatchTimeInterval,
        read: @escaping @Sendable (String) -> UncachedReadResult
    ) {
        self.read = read
    }

    public func currentMount(of volume: Volume) async throws -> VolumeMount? {
        nil
    }

    public func readFirstBytes(atPath path: String) async throws -> UncachedReadResult {
        let read = self.read
        DispatchQueue.global().async { _ = read(path) }
        return .gone
    }

    static func sessionID(ofMountAt path: String) -> UInt64? {
        nil
    }
}
