/// Decides which check for changes is due (decision 0017).
///
/// All times are in milliseconds since 1970. One later than now can only come from
/// a clock that was set back since. It says nothing about how long ago that was, so
/// it counts as more than a day. The check that follows saves the new time, so
/// that happens only once.
public struct RescanSchedule: Equatable, Sendable {
    /// How the last check ended since chidori was opened. It isn't saved.
    public enum LastEnd: Equatable, Sendable {
        case notYet
        /// It finished, or there was none yet.
        case finished
        /// It lost the volume, so there are folders left that it didn't look at.
        case cutShort(startedAt: Int64)
        /// The user stopped it, or it failed in a way that trying again soon
        /// wouldn't help.
        case givenUp(at: Int64)
    }

    public enum Check: Equatable, Sendable {
        case none
        /// Looking for changes in all folders. If an earlier check began with that and didn't
        /// finish, `goingOnSince` is when: folders that were checked later are done.
        case allFolders(goingOnSince: Int64?, isDaily: Bool)
        /// Only reading photos that have no fingerprint yet, if there are any, until all folders
        /// are due again.
        case fingerprints(until: Int64)
    }

    /// The time saved in the catalog, or nil if no check has finished yet.
    public var lastRescanAt: Int64?
    public var lastEnd: LastEnd

    private static let day: Int64 = 24 * 60 * 60 * 1_000

    public init(lastRescanAt: Int64?, lastDailyAt: Int64?, lastEnd: LastEnd) {
        self.lastRescanAt = lastRescanAt
        self.lastEnd = lastEnd
    }

    public func dueCheck(at now: Int64) -> Check {
        switch lastEnd {
        case .cutShort(let start):
            return Self.allFolders(since: start, at: now)
        case .givenUp(let time):
            return Self.isWithinADay(since: time, at: now) ? .none : dailyCheck(at: now)
        case .notYet, .finished:
            if let lastRescanAt, Self.isWithinADay(since: lastRescanAt, at: now) {
                return .fingerprints(until: lastRescanAt + Self.day)
            }
            return dailyCheck(at: now)
        }
    }

    /// No time is saved when a check begins. But only this one, or an index job, can have
    /// looked at a folder since it became due, a day after the last one. It is finished once all
    /// were looked at, however long that takes. Otherwise it might never be, if chidori is open
    /// only shortly each day.
    private func dailyCheck(at now: Int64) -> Check {
        guard let lastRescanAt else { return .allFolders(goingOnSince: nil, isDaily: true) }
        let (start, overflows) = lastRescanAt.addingReportingOverflow(Self.day)
        return overflows ? .allFolders(goingOnSince: nil, isDaily: true) : Self.allFolders(since: start, at: now)
    }

    /// A start later than now can only come from a clock that was set back, so nothing is done.
    private static func allFolders(since start: Int64, at now: Int64) -> Check {
        .allFolders(goingOnSince: start > now ? nil : start, isDaily: true)
    }

    private static func isWithinADay(since start: Int64, at now: Int64) -> Bool {
        isWithin(days: 1, since: start, at: now)
    }

    /// Whether `start` was in the last days before `now`. A time later than now wasn't.
    static func isWithin(days: Int64, since start: Int64, at now: Int64) -> Bool {
        // Doesn't crash on a damaged time in the catalog, unlike `-`.
        let (age, overflows) = now.subtractingReportingOverflow(start)
        return !overflows && (0..<days * day).contains(age)
    }
}
