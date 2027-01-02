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
    /// Lets macOS connect the share of a network volume that isn't mounted.
    case connect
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

/// Why connecting the volume didn't work.
enum ConnectFailure: Equatable {
    case mount(VolumeMountFailure)
    /// macOS says that the share is mounted, but the library's volume still isn't there.
    case libraryNotFound
}

/// What came of choosing Connect, as long as the volume is away.
enum VolumeConnecting: Equatable {
    case idle
    case connecting
    case failed(ConnectFailure)
}

extension VolumeConnecting {
    /// What the window says about it, or nil while there is nothing to say.
    var text: String? {
        switch self {
        case .idle:
            return nil
        case .connecting:
            return "Connecting to the volume. macOS may ask for your password."
        case .failed(let failure):
            let reason = switch failure {
            case .mount(.noAnswer): "The server didn't answer."
            case .mount(.serverNotReached): "The server can't be reached."
            case .mount(.notAllowed): "The server didn't accept the user name or password."
            case .mount(.shareNotFound): "The server has no such share."
            case .mount(.other(let number)): "macOS gave error \(number)."
            case .libraryNotFound: "macOS connected a share, but chidori can't find your library on it."
            }
            return "Couldn't connect. \(reason) Choose Connect to try again."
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
    /// The button in the toolbar. Nil while there is nothing to index, pause, resume or reconnect. A
    /// check never changes it.
    let button: LibraryStatusControl?
    /// What else can be done about a job or a check that goes on or waits. The details have a button for each.
    let others: [LibraryStatusControl]
    /// The button and the others.
    var controls: [LibraryStatusControl] { [button].compactMap(\.self) + others }
    /// Whether a job waits that can go on now. Whatever says that it is paused then has Resume
    /// Indexing. Never without the volume, where the button couldn't work.
    var offersResume: Bool { button == .resume }
    /// The second row of buttons in the details. Resume Indexing is the only one that the toolbar
    /// has too: otherwise the details could only abandon a paused job.
    var detailsRow: [LibraryStatusControl] { (offersResume ? [.resume] : []) + others }
    /// The button if it starts or resumes indexing. It is the one tinted button of the window.
    var highlightedControl: LibraryStatusControl? {
        switch button {
        case .resume, .start:
            button
        default:
            nil
        }
    }
    /// Other ways to start index work, with buttons in the same place.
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
        check: FolderCheck? = nil,
        rescannedFolder: String = "the open folder",
        volumeKind: VolumeIdentity.Kind = .network,
        connecting: VolumeConnecting = .idle
    ) {
        let job = coverage.activeJob
        // Only while the volume is away.
        let connect = volume == .unavailable ? connecting.text : nil
        let silence = volume == .noAnswer ? LibrarySummaryText.volumeText(volume, of: volumeKind) : nil
        let volumeButton: LibraryStatusControl = volumeKind == .local ? .checkVolume : .connect
        let noun = volumeKind == .local ? "drive" : "volume"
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
            obstacle = volume == .unavailable ? connect ?? LibrarySummaryText.volumeText(volume, of: volumeKind) : silence
            text = Self.joined(progress.map(LibrarySummaryText.progressText) ?? activity, next, connect, silence)
            button = .pause
            others = stop
            more = []
        } else if volume == .unavailable {
            activity = nil
            next = nil
            let away = switch job?.status {
            case .running:
                "The last indexing run didn't finish. Connect the \(noun) to resume it."
            case .interrupted:
                "Indexing is paused. Connect the \(noun) to resume it."
            case .queued:
                "Indexing is queued. Connect the \(noun) to start it."
            case .completed, nil:
                LibrarySummaryText.volumeText(volume, of: volumeKind)
            }
            let obstacle = connect ?? away
            self.obstacle = obstacle
            text = obstacle
            // Abandoning works without the volume, because it only changes the
            // catalog.
            button = volumeButton
            others = job == nil ? [] : [.abandon]
            more = []
        } else {
            next = nil
            // Opening a folder checks it too, so only the text changes. The
            // buttons stay in place while a folder-open rescan runs.
            activity = switch check {
            case .folders(let name): "Checking \(name) for changes"
            case .onlyReadingPhotos: "Reading photos, so that labels and keywords follow them when they move"
            case .user, .automatic: "Checking for changes"
            case nil: isRescanning ? "Checking \(rescannedFolder) for changes" : nil
            }
            // No job runs right now, so a running one is left from a crash.
            let jobState: String? = switch job?.status {
            case .running: "The last indexing run didn't finish. Resume Indexing continues it safely."
            case .interrupted: "Indexing is paused"
            case .queued: "Indexing is queued"
            case .completed, nil: nil
            }
            let obstacles = Self.joined(silence, jobState)
            obstacle = obstacles.isEmpty ? nil : obstacles
            text = Self.joined(activity, obstacle, coverageText)
            let actions = LibraryIndexActions(coverage: coverage, selection: selection)
            guard job == nil else {
                button = .resume
                others = [.abandon] + stop
                // An automatic job makes room for the user's own. The button resumes it, so the
                // suggestion is among the other ways to start.
                more = coverage.hasUserJob ? [] : [actions.primary].compactMap(\.self) + actions.more
                return
            }
            button = actions.primary.map { .start($0) }
            others = stop
            more = actions.more
        }
    }

    private static func joined(_ texts: String?...) -> String {
        texts.compactMap(\.self).reduce("") { text, next in
            text.isEmpty ? next : text + (text.hasSuffix(".") ? " " : ". ") + next
        }
    }
}
