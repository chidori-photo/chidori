import ChidoriDomain
import Foundation

/// The entry of one run of an index job in the event log (decision 0030, section 7).
///
/// A run begins when the job starts or goes on, and ends when it is done, paused, taken over or
/// failed. Each run is an entry of its own, so its times say how long it took, also if the job
/// waited for days, and nothing has to look up an earlier entry.
///
/// It only takes notes of what the run knows anyway, and no call of it waits or throws, so nothing
/// of the job depends on the log (system invariant S10).
struct IndexJobEntry {
    private let log: EventLog
    private let work: LoggedWork
    private var details: LoggedIndexJob
    private let clock: any CatalogClock
    /// By the time the Mac was awake, so that sleep and a clock that is set don't count.
    private let began: Duration

    /// Begins the entry, which then says that it runs.
    ///
    /// - Parameter folders: All folders of the catalog.
    init(in log: EventLog, clock: any CatalogClock, of job: IndexJob, isResumed: Bool, folders: [Folder]) {
        var details = LoggedIndexJob(isResumed: isResumed, isAutomatic: job.isAutomatic)
        if !job.scope.isEverything {
            // The chosen folder, or the one that all of them are in or below.
            let chosen = folders.filter { job.scope.selectedFolderIDs.contains($0.id) }
                .map { CommonFolder(id: $0.id, path: $0.path) }
            let shared = chosen.dropFirst().reduce(chosen.first) { common, next in common?.shared(with: next) }
            details.folder = shared.map(LoggedFolder.init)
        }
        self.log = log
        self.clock = clock
        began = clock.awakeTime()
        self.details = details
        work = log.begin(.indexJob(details))
    }

    /// Notes how far the run has come. It is only written when the run ends.
    ///
    /// - Parameter indexedCount: The folders that were read, not those that failed, are gone or are
    ///   inside one of those.
    mutating func count(_ job: IndexJobWork, indexedCount: Int, photoCount: Int) {
        details.folderCount = job.foundFolderCount
        details.indexedCount = indexedCount
        details.failedCount = job.failedFolderCount
        details.photoCount = photoCount
    }

    mutating func end(_ state: EventState) {
        details.seconds = (clock.awakeTime() - began) / .seconds(1)
        log.end(work, state, .indexJob(details))
    }

    /// A run that was canceled or lost its place to another was stopped. Anything else failed.
    mutating func end(after error: any Error) {
        guard !(error is CancellationError) else {
            end(.stopped)
            return
        }
        details.cause = IndexJobCause(error).rawValue
        // Errors of these types hold only numbers. Others could name files.
        details.error = switch error {
        case is IndexingError, is CatalogError, is FileSystemError: String(describing: error)
        default: "\((error as NSError).domain) \((error as NSError).code)"
        }
        end(.failed)
    }
}

extension IndexJobCause {
    init(_ error: any Error) {
        self = switch error {
        case IndexingError.volumeUnavailable: .volumeUnavailable
        case IndexingError.volumeDisconnected: .volumeDisconnected
        case IndexingError.tooManyFolderFailures: .tooManyFailures
        case IndexingError.imageDecoderUnavailable: .decoderMissing
        case CatalogError.damaged: .catalogDamaged
        case CatalogError.macFull: .macFull
        default: .other
        }
    }
}
