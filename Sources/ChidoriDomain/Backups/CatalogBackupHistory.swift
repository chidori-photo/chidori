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

    public init(lastBackup: Date? = nil, firstUse: Date? = nil) {
        self.lastBackup = lastBackup
        self.firstUse = firstUse
    }

    /// Whether it is time for the daily backup. Not implemented yet.
    public func isDue(at now: Date) -> Bool { false }

    /// Whether backups have been missing for too long. Not implemented yet.
    public func isOverdue(at now: Date) -> Bool { false }
}
