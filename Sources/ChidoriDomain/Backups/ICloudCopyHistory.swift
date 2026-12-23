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
    /// When the newest copy was made that macOS has uploaded.
    public var lastUploaded: Date?

    public init(turnedOn: Date? = nil, lastCopy: Date? = nil, lastUploaded: Date? = nil) {
        self.turnedOn = turnedOn
        self.lastCopy = lastCopy
        self.lastUploaded = lastUploaded
    }

    public var isOn: Bool { turnedOn != nil }

    /// Whether it is time for the daily copy.
    public func isDue(at now: Date) -> Bool {
        isOn && CatalogBackupHistory(lastBackup: lastCopy).isDue(at: now)
    }

    /// Whether nothing has been uploaded for so long that the user should know. A
    /// copy that never leaves the Mac protects from nothing.
    public func isOverdue(at now: Date) -> Bool {
        isOn && CatalogBackupHistory(lastBackup: lastUploaded, folderChosen: turnedOn).isOverdue(at: now)
    }
}
