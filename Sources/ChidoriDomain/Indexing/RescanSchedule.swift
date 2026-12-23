/// Decides which check for changes is due (decision 0017).
///
/// All times are in milliseconds since 1970. One later than now can only come from
/// a clock that was set back since. It says nothing about how long ago that was, so
/// it counts as more than a day. The check that follows saves the new time, so
/// that happens only once.
public struct RescanSchedule: Equatable, Sendable {
    /// How the last check ended since chidori was opened. It isn't saved.
    public enum LastEnd: Equatable, Sendable {
        /// It finished, or there was none yet.
        case finished
        /// It reached the hashing limit or lost the volume, so there is more to do.
        case cutShort
        /// The user stopped it, or it failed in a way that trying again soon
        /// wouldn't help.
        case givenUp(at: Int64)
    }

    public enum Check: Equatable, Sendable {
        case none
        case allFolders
        /// Only of folders with photos that were indexed after `since` and have no
        /// fingerprint yet, if there are any.
        case newPhotos(since: Int64)
    }

    /// The time saved in the catalog, or nil if no check has finished yet.
    public var lastRescanAt: Int64?
    public var lastEnd: LastEnd

    private static let day: Int64 = 24 * 60 * 60 * 1_000

    public init(lastRescanAt: Int64?, lastEnd: LastEnd = .finished) {
        self.lastRescanAt = lastRescanAt
        self.lastEnd = lastEnd
    }

    public func dueCheck(at now: Int64) -> Check {
        switch lastEnd {
        case .cutShort:
            return .allFolders
        case .givenUp(let time):
            return Self.isWithinADay(since: time, at: now) ? .none : .allFolders
        case .finished:
            guard let lastRescanAt, Self.isWithinADay(since: lastRescanAt, at: now) else {
                return .allFolders
            }
            return .newPhotos(since: lastRescanAt)
        }
    }

    private static func isWithinADay(since start: Int64, at now: Int64) -> Bool {
        // Doesn't crash on a damaged time in the catalog, unlike `-`.
        let (age, overflows) = now.subtractingReportingOverflow(start)
        return !overflows && (0..<day).contains(age)
    }
}
