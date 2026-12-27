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

    /// Set for a second after each change of the icon. Tests wait for its end.
    private(set) var pause: Task<Void, Never>?

    /// Tests pass a pause that they end themselves.
    init(
        icon: any DockIcon,
        pauseBetweenUpdates: @escaping () async -> Void = { try? await Task.sleep(for: .seconds(1)) }
    ) {
    }

    func show(_ job: Job) {}
}
