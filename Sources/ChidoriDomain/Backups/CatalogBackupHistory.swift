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
    /// When the folder was chosen, or its backups were switched on again after that.
    public var folderChosen: Date?

    static let day: TimeInterval = 24 * 60 * 60

    public init(lastBackup: Date? = nil, duration: TimeInterval? = nil, folderChosen: Date? = nil) {
        self.lastBackup = lastBackup
        self.duration = duration
        self.folderChosen = folderChosen
    }

    /// Whether it is time for the daily backup.
    public func isDue(at now: Date) -> Bool {
        guard let lastBackup else {
            return true
        }
        return !Self.isWithin(Self.day, since: lastBackup, at: now)
    }

    /// Whether backups have been missing for so long that the user should know:
    /// for three days, or for one day if there has never been one. The time while they were
    /// switched off doesn't count, so after that there is a day for the next one too.
    public func isOverdue(at now: Date) -> Bool {
        if let folderChosen, Self.isWithin(Self.day, since: folderChosen, at: now) {
            return false
        }
        guard let lastBackup else {
            return folderChosen != nil
        }
        return !Self.isWithin(3 * Self.day, since: lastBackup, at: now)
    }

    static func isWithin(_ limit: TimeInterval, since start: Date, at now: Date) -> Bool {
        (0..<limit).contains(now.timeIntervalSince(start))
    }
}
