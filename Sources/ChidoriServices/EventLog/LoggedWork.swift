import ChidoriDomain

/// One piece of work that has an entry from its start to its end (decision 0030, section 7).
///
/// `EventLog.begin` makes it. Whoever does the work hands it back with each change, and so the log
/// replaces the same row. It is only a number and a time, so nothing of the work depends on whether
/// the row was ever saved.
public struct LoggedWork: Sendable, Equatable {
    /// Counts up in each run of chidori.
    let number: Int
    let startedAt: Int64
}

/// Why an index job failed, as a name that stays the same. What isn't in this list is `other`,
/// with the error itself beside it.
public enum IndexJobCause: String, CaseIterable, Sendable {
    case volumeUnavailable, volumeDisconnected, tooManyFailures, decoderMissing, catalogDamaged, macFull, other
}

/// One run of an index job, from its start or the moment it went on, to its end or pause.
public struct LoggedIndexJob: EventDetails {
    /// It had been paused, interrupted or taken over, and went on now.
    public var isResumed: Bool
    /// chidori queued it itself, for new folders inside chosen ones.
    public var isAutomatic: Bool
    /// The folders this run had to index, or 0 while that isn't known.
    public var folderCount: Int
    /// How many of them were indexed.
    public var indexedCount: Int
    /// Photos and videos that were read in this run.
    public var photoCount: Int
    /// Folders that couldn't be read or took too long.
    public var failedCount: Int
    /// Where the chosen folders are, or nil for the whole library.
    public var folder: LoggedFolder?
    /// An `IndexJobCause`, or a name that only a newer version knows.
    public var cause: String?
    /// The error with its codes, as Swift writes it. Never a sentence, and no paths.
    public var error: String?
    /// How long the run took, by the time the Mac was awake. Nil while it runs.
    public var seconds: Double?

    public init(
        isResumed: Bool = false, isAutomatic: Bool = false, folderCount: Int = 0, indexedCount: Int = 0,
        photoCount: Int = 0, failedCount: Int = 0, folder: LoggedFolder? = nil, cause: String? = nil,
        error: String? = nil, seconds: Double? = nil
    ) {
        self.isResumed = isResumed
        self.isAutomatic = isAutomatic
        self.folderCount = folderCount
        self.indexedCount = indexedCount
        self.photoCount = photoCount
        self.failedCount = failedCount
        self.folder = folder
        self.cause = cause
        self.error = error
        self.seconds = seconds
    }

    /// A NAS that went away is normal, so that is only a warning, as are folders that failed.
    var severity: EventSeverity {
        switch cause {
        case nil: failedCount > 0 ? .warning : .routine
        case IndexJobCause.volumeUnavailable.rawValue, IndexJobCause.volumeDisconnected.rawValue: .warning
        default: .error
        }
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case folder, cause, error, seconds
        case isResumed = "resumed"
        case isAutomatic = "automatic"
        case folderCount = "folders"
        case indexedCount = "done"
        case photoCount = "photos"
        case failedCount = "failed"
    }
}
