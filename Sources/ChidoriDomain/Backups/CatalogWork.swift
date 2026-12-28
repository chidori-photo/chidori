import Foundation

/// How much the user has changed in the catalog so far, and when that is enough for another
/// backup on the same day (decision 0014).
///
/// It is one number that only grows. Each place for backups remembers what it was at its own last
/// backup, so the difference is what that place doesn't have yet.
///
/// It is about changes, not about what is in the catalog: 500 photos that get another label are
/// 500, although there are as many labels as before.
public struct CatalogWork: Equatable, Sendable {
    /// After so many photos were given or lost a label, rating or keyword, there is another backup.
    /// This is the only place for the number.
    public static let photosPerBackup = 500
    /// How long the user must have changed nothing, so that a backup doesn't come in the middle.
    static let quietTime: TimeInterval = 3 * 60
    /// The least time between a backup and another one because of this.
    static let timeBetweenBackups: TimeInterval = 60 * 60

    /// A photo counts once for each change to it. A change that is about no photo, such as a new
    /// smart collection, counts as one.
    public var photoCount: Int
    public var lastChange: Date?
    /// The file (`CatalogCopier.catalogFileID`) that all this is about, or nil if none was opened yet.
    public var catalogFileID: UInt64?

    public init(photoCount: Int = 0, lastChange: Date? = nil, catalogFileID: UInt64? = nil) {
        self.photoCount = photoCount
        self.lastChange = lastChange
        self.catalogFileID = catalogFileID
    }

    public mutating func add(photos count: Int, at now: Date) {
        photoCount += count
        lastChange = now
    }

    /// Notes which file chidori has opened. Another one than before counts as a lot of work,
    /// because nobody knows how much is different in it. The takeover from LightCraft puts one
    /// there, and so does restoring a backup.
    public mutating func open(catalog fileID: UInt64, at now: Date) {
        if let catalogFileID, catalogFileID != fileID {
            add(photos: Self.photosPerBackup, at: now)
        }
        catalogFileID = fileID
    }

    /// Whether so much is missing in the last backup that there should be another one now.
    ///
    /// A time later than now is from before the clock was set back, so nothing waits for it.
    func needsBackup(at now: Date, after lastBackup: Date?, with photoCountThen: Int) -> Bool {
        photoCount - photoCountThen >= Self.photosPerBackup
            && CatalogBackupHistory.timeLeft(of: Self.quietTime, since: lastChange, at: now) == 0
            && CatalogBackupHistory.timeLeft(of: Self.timeBetweenBackups, since: lastBackup, at: now) == 0
    }
}
