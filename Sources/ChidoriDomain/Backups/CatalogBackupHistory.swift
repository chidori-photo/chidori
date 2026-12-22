import Foundation

/// What chidori remembers about its catalog backups, and what follows from it
/// (decision 0014).
///
/// A time later than now can only come from a clock that was set back since. It
/// says nothing about how long ago the backup was made, so it counts as too old.
public struct CatalogBackupHistory: Equatable, Sendable {
    /// When the newest complete backup was made, or nil if there is none.
    public var lastBackup: Date?
    /// When chidori first could have made one.
    public var firstUse: Date?

    static let day: TimeInterval = 24 * 60 * 60

    public init(lastBackup: Date? = nil, firstUse: Date? = nil) {
        self.lastBackup = lastBackup
        self.firstUse = firstUse
    }

    /// Whether it is time for the daily backup.
    public func isDue(at now: Date) -> Bool {
        guard let lastBackup else {
            return true
        }
        return !Self.isWithin(Self.day, since: lastBackup, at: now)
    }

    /// Whether backups have been missing for so long that the user should know:
    /// for three days, or for one day if there has never been one.
    public func isOverdue(at now: Date) -> Bool {
        if let lastBackup {
            return !Self.isWithin(3 * Self.day, since: lastBackup, at: now)
        }
        return firstUse.map { !Self.isWithin(Self.day, since: $0, at: now) } ?? false
    }

    private static func isWithin(_ limit: TimeInterval, since start: Date, at now: Date) -> Bool {
        (0..<limit).contains(now.timeIntervalSince(start))
    }
}
