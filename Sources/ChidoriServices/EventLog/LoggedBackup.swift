/// A part of a backup, as a name that stays the same.
public enum LoggedBackupStep: String, Sendable {
    /// Copying the catalog on the Mac and checking the copy. Only the first place needs it.
    case copying
    case sending
    case readingBack
    case copyingToICloud
}

/// One part of a backup and how long it took.
public struct LoggedBackupPart: Codable, Equatable, Sendable {
    /// A `LoggedBackupStep`, or a name that only a newer version knows.
    public var name: String
    public var seconds: Double

    public init(name: String, seconds: Double) {
        self.name = name
        self.seconds = seconds
    }

    public init(_ step: LoggedBackupStep, seconds: Double) { self.init(name: step.rawValue, seconds: seconds) }
}

/// Why a backup failed, as a name that stays the same.
public enum LoggedBackupCause: String, CaseIterable, Sendable {
    case notConnected, folderMissing, folderInsideLibrary, tookTooLong, noPermission, nasFull, nasFailed, copyDamaged,
        macFull, catalogNotCopied, catalogDamaged
    /// Only iCloud Drive: it is off or nobody is signed in, or something else went wrong there.
    case unavailable, failed
}

/// One backup of the catalog to one place, the folder on the NAS or iCloud Drive.
public struct LoggedBackup: EventDetails {
    /// Nil if there was no copy of the catalog.
    public var byteCount: Int64?
    /// How long it took, as the window says. Nil while it runs or if it didn't work.
    public var seconds: Double?
    /// The parts that are over, the first first.
    public var parts: [LoggedBackupPart]
    /// The `LoggedBackupStep` that runs. Nil once the backup is over.
    public var part: String?
    /// A `LoggedBackupCause`, or a name that only a newer version knows.
    public var cause: String?

    public init(
        byteCount: Int64? = nil, seconds: Double? = nil, parts: [LoggedBackupPart] = [], part: String? = nil,
        cause: String? = nil
    ) {
        self.byteCount = byteCount
        self.seconds = seconds
        self.parts = parts
        self.part = part
        self.cause = cause
    }

    /// A NAS that isn't there is normal, as is iCloud Drive that is off, so those are only warnings.
    var severity: EventSeverity {
        switch cause {
        case nil: .routine
        case LoggedBackupCause.notConnected.rawValue, LoggedBackupCause.unavailable.rawValue: .warning
        default: .error
        }
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case seconds, parts, part, cause
        case byteCount = "bytes"
    }
}
