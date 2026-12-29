/// Decides which check for changes is due (decision 0017).
///
/// All times are in milliseconds since 1970. One later than now can only come from
/// a clock that was set back since. It says nothing about how long ago that was, so
/// a check is due. That one saves the new time, so it happens only once.
public struct RescanSchedule: Equatable, Sendable {
    /// How the last check ended since chidori was opened. It isn't saved.
    public enum LastEnd: Equatable, Sendable {
        /// There was none yet. One is due then, because it finds changed folders within minutes.
        case notYet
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
        /// finish, `goingOnSince` is when, or before that: folders that were listed later are done
        /// if they haven't changed since.
        ///
        /// Once a day, it also reads all labeled twins again (`isDaily`), because no folder's time
        /// says whether that is needed.
        case allFolders(goingOnSince: Int64?, isDaily: Bool)
        /// Only reading photos that have no fingerprint yet, if there are any, until all folders
        /// are due again.
        case fingerprints(until: Int64)
    }

    /// The time saved in the catalog, or nil if no check has finished yet.
    public var lastRescanAt: Int64?
    /// When the last daily one finished, or nil if none has.
    public var lastDailyAt: Int64?
    public var lastEnd: LastEnd

    private static let day: Int64 = 24 * 60 * 60 * 1_000
    /// Asking all folders for their times takes a minute or two.
    private static let timeBetweenChecks: Int64 = 4 * 60 * 60 * 1_000

    public init(lastRescanAt: Int64?, lastDailyAt: Int64?, lastEnd: LastEnd) {
        self.lastRescanAt = lastRescanAt
        self.lastDailyAt = lastDailyAt
        self.lastEnd = lastEnd
    }

    public func dueCheck(at now: Int64) -> Check {
        switch lastEnd {
        case .cutShort(let start):
            return allFolders(since: start, at: now)
        case .givenUp(let time) where Self.isWithin(Self.day, since: time, at: now):
            return .none
        case .finished:
            if let lastRescanAt, Self.isWithin(Self.timeBetweenChecks, since: lastRescanAt, at: now) {
                return .fingerprints(until: lastRescanAt + Self.timeBetweenChecks)
            }
        case .notYet, .givenUp:
            break
        }
        // No time is saved when a check begins. But only one that didn't finish, or an index job, can have
        // listed a folder since the last one ended.
        return allFolders(since: lastRescanAt, at: now)
    }

    private func allFolders(since start: Int64?, at now: Int64) -> Check {
        // The next one is due hours later, so with a whole day some would be nearly 28 hours apart.
        let isDaily = lastDailyAt.map { !Self.isWithin(Self.day - Self.timeBetweenChecks, since: $0, at: now) } ?? true
        return .allFolders(goingOnSince: start.flatMap { $0 <= now ? $0 : nil }, isDaily: isDaily)
    }

    /// Whether `start` was in the last days before `now`. A time later than now wasn't.
    static func isWithin(days: Int64, since start: Int64, at now: Int64) -> Bool {
        isWithin(days * day, since: start, at: now)
    }

    private static func isWithin(_ length: Int64, since start: Int64, at now: Int64) -> Bool {
        // Doesn't crash on a damaged time in the catalog, unlike `-`.
        let (age, overflows) = now.subtractingReportingOverflow(start)
        return !overflows && (0..<length).contains(age)
    }
}
