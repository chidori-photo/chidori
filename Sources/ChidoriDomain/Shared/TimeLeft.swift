/// About how long something still takes, rounded as people say it: nobody can promise seconds.
public struct TimeLeft: Equatable, Comparable, Sendable {
    /// 0 for less than one minute. From an hour on, only whole hours.
    public let minutes: Int

    public init(seconds: Double) {
        let exact = seconds / 60
        let unit: Double = switch exact {
        case ..<5: 1
        case ..<20: 5
        case ..<60: 10
        default: 60
        }
        minutes = exact < 1 ? 0 : Int((exact / unit).rounded() * unit)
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
    /// The speed of this last while counts.
    private let window: Duration
    /// How much was done when, oldest first. A few dozen at most.
    private var notes: [(time: Duration, done: Double)] = []
    private var estimate: TimeLeft?

    /// - Parameter window: A change of speed shows after about this long, and a third of it is
    ///   needed for a first estimate. So choose more for a task that takes hours.
    public init(window: Duration = .seconds(30)) {
        self.window = window
    }

    /// - Parameter done: How much of the whole task is done, from 0 to 1.
    public mutating func note(done: Double, at time: Duration) {
        if hasPaused(at: time) {
            // Neither the pause nor the speed before it says anything about what comes now.
            notes = []
            estimate = nil
        }
        // Many a second would only cost memory, so the newest one moves on until it has a place.
        if notes.count > 1, notes[notes.count - 1].time - notes[notes.count - 2].time < window / 30 {
            notes.removeLast()
        }
        notes.append((time, done))
        while notes.count > 2, notes[1].time <= time - window {
            notes.removeFirst()
        }
        guard let seconds = secondsLeft else {
            return
        }
        let new = TimeLeft(seconds: seconds)
        guard let old = estimate else {
            estimate = isSteady ? new : nil
            return
        }
        // Back to a longer time only if that is clear, or it would jump back and forth.
        if new < old || TimeLeft(seconds: seconds / 1.15) > old {
            estimate = new
        }
    }

    /// Nil while the speed isn't steady yet, or nothing gets done.
    public func timeLeft(at time: Duration) -> TimeLeft? {
        hasPaused(at: time) ? nil : estimate
    }

    private var secondsLeft: Double? {
        guard let first = notes.first, let last = notes.last, last.done > first.done else {
            return nil
        }
        return (1 - last.done) * ((last.time - first.time) / .seconds(1)) / (last.done - first.done)
    }

    /// Whether the task was about as fast at first as in all of this time.
    private var isSteady: Bool {
        guard let first = notes.first, let last = notes.last, notes.count > 2,
              last.time - first.time >= window / 3 else {
            return false
        }
        func speed(until end: (time: Duration, done: Double)) -> Double {
            (end.done - first.done) / ((end.time - first.time) / .seconds(1))
        }
        let (atFirst, inAll) = (speed(until: notes[notes.count / 2]), speed(until: last))
        return abs(atFirst - inAll) <= max(atFirst, inAll) / 5
    }

    /// Whether nothing got done for longer than usual. A task with large parts has long breaks
    /// between two notes anyway.
    private func hasPaused(at time: Duration) -> Bool {
        guard let first = notes.first, let last = notes.last, notes.count > 1 else {
            return false
        }
        let usual = (last.time - first.time) / (notes.count - 1)
        return time - last.time > max(window / 3, usual * 3)
    }
}
