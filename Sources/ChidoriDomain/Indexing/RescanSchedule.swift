/// Decides when the next check of all indexed folders is due (decision 0017).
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
        case newPhotos(since: Int64)
    }

    /// The time saved in the catalog, or nil if no check has finished yet.
    public var lastRescanAt: Int64?
    /// Whether photos were indexed since then that have no fingerprint yet.
    public var hasNewPhotos: Bool
    public var lastEnd: LastEnd

    private static let day: Int64 = 24 * 60 * 60 * 1_000

    public init(lastRescanAt: Int64?, hasNewPhotos: Bool = false, lastEnd: LastEnd = .finished) {
        self.lastRescanAt = lastRescanAt
        self.hasNewPhotos = hasNewPhotos
        self.lastEnd = lastEnd
    }

    public func dueCheck(at now: Int64) -> Check {
        isDue(at: now) ? .allFolders : .none // Not implemented yet.
    }

    public func isDue(at now: Int64) -> Bool {
        switch lastEnd {
        case .cutShort:
            return true
        case .givenUp(let time):
            return !Self.isWithinADay(since: time, at: now)
        case .finished:
            guard let lastRescanAt, !hasNewPhotos else {
                return true
            }
            return !Self.isWithinADay(since: lastRescanAt, at: now)
        }
    }

    private static func isWithinADay(since start: Int64, at now: Int64) -> Bool {
        // Doesn't crash on a damaged time in the catalog, unlike `-`.
        let (age, overflows) = now.subtractingReportingOverflow(start)
        return !overflows && (0..<day).contains(age)
    }
}
