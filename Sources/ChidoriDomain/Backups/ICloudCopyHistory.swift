import Foundation

/// What chidori remembers about the copies of its backups in iCloud Drive, and
/// what follows from it (decision 0014).
///
/// They have a schedule of their own, so that a NAS that is away doesn't hold them
/// up. Turning them off and on again doesn't start a new history.
public struct ICloudCopyHistory: Equatable, Sendable {
    /// When the copies were turned on, or nil if they are off.
    public var turnedOn: Date?
    /// When the newest copy was put into iCloud Drive on this Mac.
    public var lastCopy: Date?
    /// How many seconds making that copy took, without its upload. Nil if nobody knows.
    public var copyDuration: TimeInterval?
    /// When the newest copy was made that macOS has uploaded.
    public var lastUploaded: Date?

    /// When the oldest copy was made that is waiting for its upload.
    public var waitingSince: Date?

    public init(
        turnedOn: Date? = nil, lastCopy: Date? = nil, copyDuration: TimeInterval? = nil,
        lastUploaded: Date? = nil, waitingSince: Date? = nil
    ) {
        self.turnedOn = turnedOn
        self.lastCopy = lastCopy
        self.copyDuration = copyDuration
        self.lastUploaded = lastUploaded
        self.waitingSince = waitingSince
    }

    public var isOn: Bool { turnedOn != nil }

    /// Whether it is time for the daily copy.
    public func isDue(at now: Date) -> Bool {
        isOn && CatalogBackupHistory(lastBackup: lastCopy).isDue(at: now)
    }

    /// Turns the copies on. Times later than now are from before the clock was set back, and
    /// would make a new start look like a problem.
    public mutating func turnOn(at now: Date) {
        func past(_ time: Date?) -> Date? { time.flatMap { $0 <= now ? $0 : nil } }
        turnedOn = now
        lastCopy = past(lastCopy)
        copyDuration = lastCopy == nil ? nil : copyDuration
        lastUploaded = past(lastUploaded)
        waitingSince = past(waitingSince)
    }

    /// Notes that there is a new copy, and how many seconds making it took.
    public mutating func add(copyFrom time: Date, took duration: TimeInterval? = nil) {
        lastCopy = time
        copyDuration = duration
        waitingSince = waitingSince ?? time
    }

    /// Notes what macOS has uploaded so far. Copies from before this was turned on don't
    /// count, unless they are in this history, or that time is wrong because the clock was
    /// set back since.
    public mutating func update(uploaded: [Date], waiting: [Date], at now: Date) {
        guard let turnedOn else {
            return
        }
        // The times in file names are whole seconds.
        let first = [turnedOn, lastCopy, waitingSince].compactMap(\.self).min() ?? turnedOn
        let start = turnedOn <= now ? first.timeIntervalSince1970.rounded(.down) : 0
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
    /// The time while they were off doesn't count, so after that there is a day for the next copy
    /// and its upload too.
    ///
    /// The age of the last uploaded copy alone says little: after a week without
    /// chidori, today's copy needs a moment as well.
    public func isOverdue(at now: Date) -> Bool {
        guard let turnedOn, !CatalogBackupHistory.isWithin(CatalogBackupHistory.day, since: turnedOn, at: now) else {
            return false
        }
        let upload = lastUploaded == nil
            ? CatalogBackupHistory(folderChosen: waitingSince)
            : CatalogBackupHistory(lastBackup: waitingSince)
        return CatalogBackupHistory(lastBackup: lastCopy, folderChosen: turnedOn).isOverdue(at: now)
            || upload.isOverdue(at: now)
    }
}
