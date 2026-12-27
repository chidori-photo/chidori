import Foundation

/// What chidori remembers about the copies of its backups in iCloud Drive, and
/// what follows from it (decision 0014).
///
/// They have a schedule of their own, so that a NAS that is away doesn't hold them
/// up.
public struct ICloudCopyHistory: Equatable, Sendable {
    /// When the copies were turned on, or nil if they are off.
    public var turnedOn: Date?
    /// When the newest copy was put into iCloud Drive on this Mac.
    public var lastCopy: Date?
    public var copyDuration: TimeInterval?
    /// When the newest copy was made that macOS has uploaded.
    public var lastUploaded: Date?

    /// When the oldest copy was made that is waiting for its upload.
    public var waitingSince: Date?

    public init(
        turnedOn: Date? = nil, lastCopy: Date? = nil, copyDuration: TimeInterval? = nil, lastUploaded: Date? = nil, waitingSince: Date? = nil
    ) {
        self.turnedOn = turnedOn
        self.lastCopy = lastCopy
        self.lastUploaded = lastUploaded
        self.waitingSince = waitingSince
    }

    public var isOn: Bool { turnedOn != nil }

    /// Whether it is time for the daily copy.
    public func isDue(at now: Date) -> Bool {
        isOn && CatalogBackupHistory(lastBackup: lastCopy).isDue(at: now)
    }

    public mutating func turnOn(at now: Date) {}

    /// Notes that there is a new copy.
    public mutating func add(copyFrom time: Date, took duration: TimeInterval? = nil) {
        lastCopy = time
        waitingSince = waitingSince ?? time
    }

    /// Notes what macOS has uploaded so far. Copies from before this was turned on
    /// don't count, unless that time is wrong because the clock was set back since.
    public mutating func update(uploaded: [Date], waiting: [Date], at now: Date) {
        guard let turnedOn else {
            return
        }
        // The times in file names are whole seconds.
        let start = turnedOn <= now ? turnedOn.timeIntervalSince1970.rounded(.down) : 0
        guard let newest = uploaded.filter({ $0.timeIntervalSince1970 >= start }).max() else {
            return
        }
        lastUploaded = newest
        // The copy that has waited longest may have been removed for newer ones.
        waitingSince = (waiting + [waitingSince].compactMap(\.self)).filter { $0 > newest }.min()
    }

    /// Whether there have been no copies, or one has waited for its upload, for so
    /// long that the user should know: for three days, or for one day if none has
    /// ever been uploaded. A copy that never leaves the Mac protects from nothing.
    ///
    /// The age of the last uploaded copy alone says little: after a week without
    /// chidori, today's copy needs a moment as well.
    public func isOverdue(at now: Date) -> Bool {
        guard isOn else {
            return false
        }
        let upload = lastUploaded == nil
            ? CatalogBackupHistory(folderChosen: waitingSince)
            : CatalogBackupHistory(lastBackup: waitingSince)
        return CatalogBackupHistory(lastBackup: lastCopy, folderChosen: turnedOn).isOverdue(at: now)
            || upload.isOverdue(at: now)
    }
}
