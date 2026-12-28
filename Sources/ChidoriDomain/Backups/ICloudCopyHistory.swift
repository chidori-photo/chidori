import Foundation

/// What chidori remembers about the copies of its backups in iCloud Drive, and
/// what follows from it (decision 0014).
///
/// They have a schedule of their own, so that a NAS that is away doesn't hold them
/// up. Turning them off and on again doesn't start a new history.
public struct ICloudCopyHistory: Equatable, Sendable {
    /// From when on there is a day for the next copy and its upload, or nil if the copies are off:
    /// when they were turned on, or somewhat earlier if they were on before (`turnOn`).
    public var turnedOn: Date?
    /// When the newest copy was put into iCloud Drive on this Mac.
    public var lastCopy: Date?
    /// How many seconds making that copy took, without its upload. Nil if nobody knows.
    public var copyDuration: TimeInterval?
    /// When the newest copy was made that macOS has uploaded.
    public var lastUploaded: Date?

    /// When the oldest copy was made that is waiting for its upload.
    public var waitingSince: Date?
    /// As in `CatalogBackupHistory`. Nil while the copies are on, or were never on.
    public var timeLeftWhileOff: TimeInterval?
    /// As in `CatalogBackupHistory`.
    public var workAtCopy: Int

    public init(
        turnedOn: Date? = nil, lastCopy: Date? = nil, copyDuration: TimeInterval? = nil,
        lastUploaded: Date? = nil, waitingSince: Date? = nil, timeLeftWhileOff: TimeInterval? = nil,
        workAtCopy: Int = 0
    ) {
        self.turnedOn = turnedOn
        self.lastCopy = lastCopy
        self.copyDuration = copyDuration
        self.lastUploaded = lastUploaded
        self.waitingSince = waitingSince
        self.timeLeftWhileOff = timeLeftWhileOff
        self.workAtCopy = workAtCopy
    }

    public var isOn: Bool { turnedOn != nil }

    /// Whether it is time for the daily copy, or for another one after a lot of work.
    public func isDue(at now: Date, after work: CatalogWork = CatalogWork()) -> Bool {
        isOn && CatalogBackupHistory(lastBackup: lastCopy, workAtBackup: workAtCopy).isDue(at: now, after: work)
    }

    public mutating func turnOff(at now: Date) {
        timeLeftWhileOff = min(CatalogBackupHistory.day, timeLeft(at: now))
        turnedOn = nil
    }

    /// Turns the copies on, and goes on where `turnOff` stopped, so that only the time in between
    /// doesn't count. What was overdue then still is.
    ///
    /// Times later than now are from before the clock was set back, and would make a new start
    /// look like a problem.
    public mutating func turnOn(at now: Date) {
        func past(_ time: Date?) -> Date? { time.flatMap { $0 <= now ? $0 : nil } }
        turnedOn = CatalogBackupHistory.start(ofDayWith: timeLeftWhileOff ?? CatalogBackupHistory.day, at: now)
        timeLeftWhileOff = nil
        lastCopy = past(lastCopy)
        copyDuration = lastCopy == nil ? nil : copyDuration
        lastUploaded = past(lastUploaded)
        waitingSince = past(waitingSince)
    }

    /// Notes that there is a new copy, how many seconds making it took, and what
    /// `CatalogWork.photoCount` was when it was begun.
    public mutating func add(copyFrom time: Date, took duration: TimeInterval? = nil, work: Int = 0) {
        lastCopy = time
        copyDuration = duration
        workAtCopy = work
        waitingSince = waitingSince ?? time
        if let timeLeft = timeLeftWhileOff, !isOn {
            // It was still being made then, so no copy is missing any more.
            timeLeftWhileOff = max(timeLeft, min(CatalogBackupHistory.day, self.timeLeft(at: time)))
        }
    }

    /// Notes what macOS has uploaded so far. Copies from before this was turned on don't
    /// count, unless they are in this history, or that time is wrong because the clock was
    /// set back since.
    public mutating func update(uploaded: [Date], waiting: [Date], at now: Date) {
        guard let turnedOn else {
            return
        }
        let first = [turnedOn, lastCopy, waitingSince].compactMap(\.self).min() ?? turnedOn
        let start = turnedOn <= now ? Self.second(first) : 0
        guard let newest = uploaded.filter({ $0.timeIntervalSince1970 >= start }).max() else {
            return
        }
        lastUploaded = newest
        // The copy that has waited longest may have been removed for newer ones.
        waitingSince = (waiting + [waitingSince].compactMap(\.self)).filter { Self.second($0) > Self.second(newest) }.min()
    }

    /// Whether there have been no copies, or one has waited for its upload, for so
    /// long that the user should know: for three days, or for one day if none has
    /// ever been uploaded. A copy that never leaves the Mac protects from nothing.
    ///
    /// The time while they were off doesn't count, but there is never more than a day after that,
    /// neither for the next copy nor for its upload.
    ///
    /// The age of the last uploaded copy alone says little: after a week without
    /// chidori, today's copy needs a moment as well.
    public func isOverdue(at now: Date) -> Bool {
        isOn && timeLeft(at: now) == 0
    }

    private func timeLeft(at now: Date) -> TimeInterval {
        let copies = CatalogBackupHistory(lastBackup: lastCopy, folderChosen: turnedOn)
        // An upload from before the copies were turned on doesn't tell whether uploads work now, so
        // a new copy has only a day for its own. The old one still is a backup like any other, good
        // for three days.
        let upload = isUploadFromBefore
            ? CatalogBackupHistory(lastBackup: lastUploaded, folderChosen: waitingSince)
            : CatalogBackupHistory(lastBackup: waitingSince)
        return max(
            CatalogBackupHistory.timeLeft(of: CatalogBackupHistory.day, since: turnedOn, at: now),
            min(copies.timeLeft(at: now) ?? 0, waitingSince == nil ? .infinity : upload.timeLeft(at: now) ?? 0))
    }

    /// Whether nothing was uploaded since the copies were turned on.
    private var isUploadFromBefore: Bool {
        guard let lastUploaded else {
            return true
        }
        return turnedOn.map { Self.second(lastUploaded) < Self.second($0) } ?? false
    }

    /// For comparing with a time from a file name, which has no fractions.
    private static func second(_ time: Date) -> TimeInterval { time.timeIntervalSince1970.rounded(.down) }
}
