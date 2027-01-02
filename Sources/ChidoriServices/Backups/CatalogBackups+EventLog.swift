import ChidoriDomain

/// The entry of one backup to one place in the event log (decision 0030, section 8).
///
/// It only takes notes, and no call of it waits or throws, so that the backup takes the same steps
/// and reports the same errors whatever is wrong with the log (system invariant S10).
struct BackupEntry {
    private let log: EventLog
    private let work: LoggedWork
    /// Makes the event of the place, such as `LoggedEvent.backupToNAS`.
    private let event: @Sendable (LoggedBackup) -> LoggedEvent
    private var details = LoggedBackup()
    /// The part that runs and when it began.
    private var current: (step: LoggedBackupStep, began: Duration)?

    /// Begins the entry, which then says that it runs.
    init(in log: EventLog, _ event: @escaping @Sendable (LoggedBackup) -> LoggedEvent) {
        self.log = log
        self.event = event
        work = log.begin(event(details))
    }

    /// A part that was done for the other place as well.
    mutating func had(_ step: LoggedBackupStep, seconds: Double) {
        details.parts.append(LoggedBackupPart(step, seconds: seconds))
    }

    /// The backup does something else now. Does nothing if it is that already.
    mutating func begin(_ step: CatalogBackupStep, at time: Duration) {
        let step = LoggedBackupStep(step)
        guard step != current?.step else { return }
        endPart(at: time)
        current = (step, time)
        details.part = step.rawValue
        log.update(work, event(details))
    }

    /// - Parameter seconds: How long it took if it worked, as the window says.
    mutating func end(
        _ state: EventState, at time: Duration, byteCount: Int64?, seconds: Double?, cause: LoggedBackupCause?
    ) {
        endPart(at: time)
        details.byteCount = byteCount
        details.seconds = seconds
        details.cause = cause?.rawValue
        log.end(work, state, event(details))
    }

    private mutating func endPart(at time: Duration) {
        guard let current else { return }
        had(current.step, seconds: (time - current.began) / .seconds(1))
        self.current = nil
        details.part = nil
    }
}

extension LoggedBackupStep {
    init(_ step: CatalogBackupStep) {
        self = switch step {
        case .preparing: .copying
        case .sending: .sending
        case .readingBack: .readingBack
        case .copyingToICloud: .copyingToICloud
        }
    }
}

extension LoggedBackupCause {
    init(_ error: CatalogBackupError) {
        self = switch error {
        case .notConnected: .notConnected
        case .folderMissing: .folderMissing
        case .folderInsideLibrary: .folderInsideLibrary
        case .tookTooLong: .tookTooLong
        case .noPermission: .noPermission
        case .nasFull: .nasFull
        case .nasFailed: .nasFailed
        case .copyDamaged: .copyDamaged
        case .macFull: .macFull
        case .catalogNotCopied: .catalogNotCopied
        case .catalogDamaged: .catalogDamaged
        }
    }

    init(_ error: ICloudCopyError) {
        self = switch error {
        case .unavailable: .unavailable
        case .noPermission: .noPermission
        case .macFull: .macFull
        case .catalog(let error): LoggedBackupCause(error)
        case .failed: .failed
        }
    }
}
