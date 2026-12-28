import ChidoriDomain
import ChidoriServices

/// An index action that a button or a menu item offers.
enum LibraryStatusControl: Hashable {
    case pause
    case resume
    /// Ends a check of all folders. The next two take its place during the other kinds of checks, so
    /// that a click never ends another one than the window showed (`ChangeChecks.StoppedCheck`).
    case stopRescan
    case stopFolderCheck
    case stopReading
    case abandon
    case checkVolume
    case retryFailed
    case start(LibraryIndexAction)
}

/// The check that is going on, and who started it.
enum FolderCheck: Equatable {
    case user
    /// The user, for the folders with this name (`ShownCheck.name`).
    case folders(String)
    /// chidori itself, because it was due.
    case automatic
    /// chidori itself, but it looks at no folder. It reads photos that have no fingerprint yet.
    case onlyReadingPhotos

    /// What ends it, and no other check.
    var stop: LibraryStatusControl {
        switch self {
        case .user, .automatic: .stopRescan
        case .folders: .stopFolderCheck
        case .onlyReadingPhotos: .stopReading
        }
    }
}

/// Whether the user can start an index job now, and what has to happen before.
enum IndexChance {
    case now
    case afterIndexing
    /// One of the user's own jobs is paused, or was left when chidori quit.
    case afterUnfinishedJob
    case withoutVolume
}

/// What the window says about the index, and which index actions it offers.
struct LibraryStatus: Equatable {
    /// What goes on, or nil if nothing does. The details say below it how far that is (`WorkLines`).
    let activity: String?
    /// The check that goes on once indexing is done.
    let next: String?
    /// Why something doesn't go on by itself: a job that is paused, or a volume that is away.
    let obstacle: String?
    /// How much is indexed.
    let coverage: String
    /// The status in one text, for the tooltip in the toolbar and the message about the volume.
    let text: String
    /// The first one is the suggested next step.
    let controls: [LibraryStatusControl]
    /// The first control if it starts or resumes indexing. It is the one tinted
    /// button of the window, so nothing stands out while there is nothing to index.
    var highlightedControl: LibraryStatusControl? {
        switch controls.first {
        case .resume, .start(.indexFolders), .start(.chooseFolders):
            controls.first
        default:
            nil
        }
    }
    /// Other ways to start index work, shown in a menu.
    let more: [LibraryIndexAction]
    /// Whether the folders that couldn't be read can be tried again now.
    let offersRetry: Bool
    let indexChance: IndexChance
    /// Whether a job of the user's could be started now.
    var canStartIndexing: Bool { indexChance == .now }

    init(
        coverage: IndexCoverage,
        volume: VolumeAvailability,
        isIndexing: Bool,
        isRescanning: Bool,
        progress: IndexProgress? = nil,
        selection: LibraryIndexAction? = nil,
        check: FolderCheck? = nil
    ) {
        let job = coverage.activeJob
        let stop = check.map { [$0.stop] } ?? []
        // Only one job can be active. An automatic one makes room for the user's.
        indexChance = if volume == .unavailable {
            .withoutVolume
        } else if isIndexing {
            .afterIndexing
        } else {
            coverage.hasUserJob ? .afterUnfinishedJob : .now
        }
        // Only one job can be active, and resuming one leaves failed folders
        // out. An automatic job makes room for the user's own.
        offersRetry = !coverage.failedFolders.isEmpty && !coverage.hasUserJob
        let coverageText = LibrarySummaryText.coverageText(coverage)
        self.coverage = coverageText
        if isIndexing {
            // There is no progress in the first moment.
            activity = progress.map { $0.isResumed ? "Indexing the rest" : "Indexing" } ?? "Starting to index"
            // A check of all folders waits until the job is done.
            next = switch check {
            case nil: nil
            case .user, .automatic: "Checking for changes continues afterwards"
            case .folders(let name): "Checking \(name) for changes comes next"
            case .onlyReadingPhotos: "Reading photos continues afterwards"
            }
            obstacle = volume == .unavailable ? LibrarySummaryText.volumeText(.unavailable) : nil
            text = Self.joined(progress.map(LibrarySummaryText.progressText) ?? activity, next)
            controls = [.pause] + stop
            more = []
        } else if volume == .unavailable {
            activity = nil
            next = nil
            let obstacle = switch job?.status {
            case .running:
                "The last indexing run didn't finish. Mount the volume in Finder to resume it."
            case .interrupted:
                "Indexing is paused. Mount the volume in Finder to resume it."
            case .queued:
                "Indexing is queued. Mount the volume in Finder to start it."
            case .completed, nil:
                LibrarySummaryText.volumeText(.unavailable)
            }
            self.obstacle = obstacle
            text = obstacle
            // Abandoning works without the volume, because it only changes the
            // catalog.
            controls = job == nil ? [.checkVolume] : [.checkVolume, .abandon]
            more = []
        } else {
            next = nil
            // Opening a folder checks it too, so only the text changes. The
            // buttons stay in place while a folder-open rescan runs.
            activity = switch check {
            case .folders(let name): "Checking \(name) for changes"
            case .onlyReadingPhotos: "Reading photos, so that labels and keywords follow them when they move"
            case .user, .automatic: "Checking for changes"
            case nil: isRescanning ? "Checking the open folder for changes" : nil
            }
            // No job runs right now, so a running one is left from a crash.
            obstacle = switch job?.status {
            case .running: "The last indexing run didn't finish. Resume continues it safely."
            case .interrupted: "Indexing is paused"
            case .queued: "Indexing is queued"
            case .completed, nil: nil
            }
            text = Self.joined(activity, obstacle, coverageText)
            let actions = LibraryIndexActions(coverage: coverage, selection: selection)
            guard job == nil else {
                controls = [.resume, .abandon] + stop
                // An automatic job makes room for the user's own. In the narrowest
                // window only the menu has space for starting one.
                more = coverage.hasUserJob ? [] : [actions.primary] + actions.more
                return
            }
            switch check {
            case nil, .automatic, .onlyReadingPhotos:
                // The user didn't start it, and it makes room for indexing. So the
                // suggested next step stays.
                controls = [.start(actions.primary)] + stop
                more = actions.more
            case .user, .folders:
                controls = stop
                more = [actions.primary] + actions.more
            }
        }
    }

    private static func joined(_ texts: String?...) -> String {
        texts.compactMap(\.self).reduce("") { text, next in
            text.isEmpty ? next : text + (text.hasSuffix(".") ? " " : ". ") + next
        }
    }
}
