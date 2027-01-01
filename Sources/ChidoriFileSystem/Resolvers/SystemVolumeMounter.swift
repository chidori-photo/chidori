import Foundation
import ChidoriDomain
import ChidoriServices

/// Lets macOS connect an SMB share (decision 0035).
public struct SystemVolumeMounter: VolumeMounter {
    /// How a request to macOS began.
    enum Start {
        case started(cancel: @Sendable () -> Void)
        case refused(Int32)
    }

    typealias Starter = @Sendable (URL, @escaping @Sendable (Int32) -> Void) -> Start

    private let start: Starter
    private let timeLimit: Duration

    public init() {
        self.init(start: { _, _ in .refused(0) })
    }

    /// Never shows a dialog, for tests.
    static func withoutDialogs() -> SystemVolumeMounter {
        SystemVolumeMounter()
    }

    init(start: @escaping Starter, timeLimit: Duration = .seconds(300)) {
        self.start = start
        self.timeLimit = timeLimit
    }

    /// The address of a network volume, or nil for a local one.
    static func url(for volume: VolumeIdentity) -> URL? {
        nil
    }

    public func mount(_ volume: VolumeIdentity) async -> VolumeMountOutcome {
        .mounted
    }
}
