/// What the connection checks that repeat have found, and when the next one comes
/// (decision 0016).
public struct ConnectionWatch: Equatable, Sendable {
    /// The wait after a first failed check, and after the Mac slept.
    public static let firstWait = Duration.seconds(3)
    public static let longestWait = Duration.seconds(60)

    /// Whether the NAS is taken not to answer.
    public private(set) var isSilent = false
    /// Whether another check is needed to know.
    public var isUnsettled: Bool { isSilent }

    public init() {}

    /// A check got no answer.
    ///
    /// - Parameter time: The awake time now.
    /// - Returns: How long to wait before the next one.
    public mutating func failed(at time: Duration) -> Duration {
        .seconds(30)
    }

    /// How long to wait before a check that follows one that says nothing about the NAS.
    public mutating func nextWait() -> Duration {
        .seconds(30)
    }

    public mutating func answered(at time: Duration) {}

    /// The Mac slept or the volume was mounted, so the next checks come soon again.
    public mutating func startOver() {}

    /// A volume that isn't mounted says nothing about the NAS, and macOS reports it when it is back.
    public mutating func unmounted() {}
}
