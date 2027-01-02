/// What the connection checks that repeat have found, and when the next one comes
/// (decision 0016).
public struct ConnectionWatch: Equatable, Sendable {
    /// The wait after a first failed check, and after the Mac slept.
    public static let firstWait = Duration.seconds(3)
    public static let longestWait = Duration.seconds(60)

    /// A NAS that stops answering again sooner than this is only said to be silent after
    /// two failed checks in a row, so that one that answers now and then doesn't flicker.
    public static let settlingTime = Duration.seconds(60)

    /// Whether the NAS is taken not to answer.
    public private(set) var isSilent = false
    /// Whether another check is needed to know, or to see it answer again.
    public var isUnsettled: Bool { isSilent || isDoubted }
    /// Whether a failed check waits for a second one to confirm it.
    private var isDoubted = false
    /// When the NAS answered after a check had failed.
    private var answeredAt: Duration?
    private var wait = firstWait

    public init() {}

    /// A check got no answer.
    ///
    /// - Parameter time: The awake time now.
    /// - Returns: How long to wait before the next one.
    public mutating func failed(at time: Duration) -> Duration {
        if !isSilent, !isDoubted, let answeredAt, time - answeredAt < Self.settlingTime {
            isDoubted = true
        } else {
            isSilent = true
            isDoubted = false
        }
        return nextWait()
    }

    /// How long to wait before a check that follows one that says nothing about the NAS.
    public mutating func nextWait() -> Duration {
        defer { wait = min(wait * 2, Self.longestWait) }
        return wait
    }

    public mutating func answered(at time: Duration) {
        if isUnsettled {
            answeredAt = time
        }
        isSilent = false
        isDoubted = false
        wait = Self.firstWait
    }

    /// The Mac slept or the volume was mounted, so the next checks come soon again.
    public mutating func startOver() {
        wait = Self.firstWait
    }

    /// A volume that isn't mounted says nothing about the NAS, and macOS reports it when it is back.
    public mutating func unmounted() {
        self = ConnectionWatch()
    }
}
