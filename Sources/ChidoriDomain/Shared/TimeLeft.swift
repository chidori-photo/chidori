/// About how long something still takes, rounded as people say it: nobody can promise seconds.
public struct TimeLeft: Equatable, Comparable, Sendable {
    /// 0 for less than one minute. From an hour on, only whole hours.
    public let minutes: Int

    public init(seconds: Double) {
        minutes = 0
    }

    public static func < (one: TimeLeft, other: TimeLeft) -> Bool { one.minutes < other.minutes }
}

/// Estimates how long a long task still takes from its speed in the last while.
///
/// Whoever does the work notes how much of it is done, with the time. Take that from a clock that
/// stands still while the Mac sleeps (`CatalogClock.awakeTime`), or a sleep counts as a pause.
///
/// There is no estimate until the speed is steady, and none while nothing gets done. In between
/// it changes rarely: it gets shorter as time passes, and longer only if the task has become
/// clearly slower.
public struct TimeLeftEstimate: Sendable {
    /// - Parameter window: A change of speed shows after about this long, and a third of it is
    ///   needed for a first estimate. So choose more for a task that takes hours.
    public init(window: Duration = .seconds(30)) {
    }

    /// - Parameter done: How much of the whole task is done, from 0 to 1.
    public mutating func note(done: Double, at time: Duration) {
    }

    /// Nil while the speed isn't steady yet, or nothing gets done.
    public func timeLeft(at time: Duration) -> TimeLeft? {
        nil
    }
}
