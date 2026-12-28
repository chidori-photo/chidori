import Foundation

/// What chidori remembers about the backups in the chosen backup folder, and what
/// follows from it (decision 0014). Another folder starts a new history. Switching the
/// backups off and on again doesn't.
///
/// A time later than now can only come from a clock that was set back since. It
/// says nothing about how long ago the backup was made, so it counts as too old.
public struct CatalogBackupHistory: Equatable, Sendable {
    /// When the newest complete backup was made, or nil if there is none.
    public var lastBackup: Date?
    /// How many seconds making that backup took. Nil if nobody knows, as for one from before
    /// chidori measured this.
    public var duration: TimeInterval?
    /// How many seconds its steps on the NAS took. Empty if nobody knows.
    public var stepTimes: [CatalogBackupStep: TimeInterval]
    /// From when on there is a day for the next backup: when the folder was chosen, or what
    /// `switchOn` makes of it.
    public var folderChosen: Date?
    /// How long there still was until the user should have known about missing backups when they
    /// were switched off, at most a day. Nil while they are on.
    public var timeLeftWhileOff: TimeInterval?
    /// What `CatalogWork.photoCount` was when the last backup was begun.
    public var workAtBackup: Int

    static let day: TimeInterval = 24 * 60 * 60

    public init(
        lastBackup: Date? = nil, duration: TimeInterval? = nil, stepTimes: [CatalogBackupStep: TimeInterval] = [:],
        folderChosen: Date? = nil, timeLeftWhileOff: TimeInterval? = nil, workAtBackup: Int = 0
    ) {
        self.lastBackup = lastBackup
        self.duration = duration
        self.stepTimes = stepTimes
        self.folderChosen = folderChosen
        self.timeLeftWhileOff = timeLeftWhileOff
        self.workAtBackup = workAtBackup
    }

    public var isOff: Bool { timeLeftWhileOff != nil }

    public mutating func switchOff(at now: Date) {
        timeLeftWhileOff = min(Self.day, timeLeft(at: now) ?? Self.day)
    }

    /// Goes on where `switchOff` stopped, so that only the time in between doesn't count. What was
    /// overdue then still is.
    public mutating func switchOn(at now: Date) {
        guard let timeLeft = timeLeftWhileOff else {
            return
        }
        folderChosen = Self.start(ofDayWith: timeLeft, at: now)
        timeLeftWhileOff = nil
    }

    /// Notes that there is a new backup, how many seconds making it and its steps on the NAS took,
    /// and what `CatalogWork.photoCount` was when it was begun.
    public mutating func add(
        backupFrom time: Date, took duration: TimeInterval? = nil,
        stepTimes: [CatalogBackupStep: TimeInterval] = [:], work: Int = 0
    ) {
        lastBackup = time
        self.duration = duration
        self.stepTimes = stepTimes
        workAtBackup = work
        if isOff {
            // It was still being made then, so none is missing any more.
            switchOff(at: time)
        }
    }

    /// Whether it is time for the daily backup, or for another one after a lot of work.
    public func isDue(at now: Date, after work: CatalogWork = CatalogWork()) -> Bool {
        Self.timeLeft(of: Self.day, since: lastBackup, at: now) == 0
            || work.needsBackup(at: now, after: lastBackup, with: workAtBackup)
    }

    /// Whether backups have been missing for so long that the user should know:
    /// for three days, or for one day if there has never been one. The time while they were
    /// switched off doesn't count, but there is never more than a day after that.
    public func isOverdue(at now: Date) -> Bool {
        timeLeft(at: now) == 0
    }

    /// How long it is until `isOverdue`, or nil if no backup is expected.
    func timeLeft(at now: Date) -> TimeInterval? {
        guard lastBackup != nil || folderChosen != nil else {
            return nil
        }
        return max(
            Self.timeLeft(of: Self.day, since: folderChosen, at: now),
            Self.timeLeft(of: 3 * Self.day, since: lastBackup, at: now))
    }

    static func timeLeft(of limit: TimeInterval, since start: Date?, at now: Date) -> TimeInterval {
        guard let start, start <= now else {
            return 0
        }
        return max(0, limit - now.timeIntervalSince(start))
    }

    /// When a day began of which so much is left now.
    static func start(ofDayWith timeLeft: TimeInterval, at now: Date) -> Date {
        now - (day - timeLeft)
    }
}
