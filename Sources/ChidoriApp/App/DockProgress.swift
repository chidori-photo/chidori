import ChidoriServices

/// Decides what the icon in the Dock shows about index jobs (decision 0026).
///
/// The model tells it whatever it learns about the job, several times a second. The icon
/// hears only what looks different, and at most once a second.
@MainActor
final class DockProgress {
    enum Job {
        /// A run has begun and hasn't reported anything yet. The icon stays as it is, because
        /// the run can still find that the NAS is away.
        case starting
        case running(IndexProgress)
        case paused
        /// Finished, failed, abandoned, or there was none.
        case over
    }

    private let icon: any DockIcon
    private let pauseBetweenUpdates: () async -> Void
    /// How much of the job is done, from 0 to 1. Nil while there is no bar.
    private var done: Double?
    /// Where the bar was when the run began. A resumed one counts only the rest.
    private var doneBefore = 0.0
    private var isPaused = false
    /// Whether the next report is the first one of a run.
    private var isStarting = false
    private var shown: DockBar?
    /// Set for a second after each change of the icon. Tests wait for its end.
    private(set) var pause: Task<Void, Never>?

    /// Tests pass a pause that they end themselves.
    init(
        icon: any DockIcon,
        pauseBetweenUpdates: @escaping () async -> Void = { try? await Task.sleep(for: .seconds(1)) }
    ) {
        self.icon = icon
        self.pauseBetweenUpdates = pauseBetweenUpdates
    }

    func show(_ job: Job) {
        switch job {
        case .starting:
            isStarting = true
        case .running(let progress):
            isPaused = false
            follow(progress)
        case .paused:
            isPaused = true
        case .over:
            isPaused = false
            done = nil
        }
        updateIcon()
    }

    private func follow(_ progress: IndexProgress) {
        if isStarting {
            isStarting = false
            // Otherwise it is another job, and the bar is still that of the last one.
            if !progress.isResumed {
                done = nil
            }
            doneBefore = done ?? 0
        }
        // With a single folder, the bar would be empty until the end.
        guard done != nil || progress.foundFolderCount > 1 else {
            return
        }
        done = max(done ?? 0, doneBefore + (1 - doneBefore) * progress.finishedShare)
    }

    private func updateIcon() {
        let bar = done.map { DockBar(percent: Int($0 * 100), isPaused: isPaused) }
        guard pause == nil, bar != shown else {
            return
        }
        shown = bar
        icon.show(bar)
        pause = Task {
            await pauseBetweenUpdates()
            pause = nil
            // Whatever came meanwhile.
            updateIcon()
        }
    }
}
