/// Counts something in the background whenever it may have changed, with a pause after each count.
///
/// The first count starts at once. While one runs, and in the pause after it, `update` only
/// notes that another one has to follow. So however much changes, there is never more than one
/// count at a time, and the last one begins after the last change.
@MainActor
final class PacedCount {
    /// Nil while there is nothing to count.
    private(set) var task: Task<Void, Never>?
    /// Whether something may have changed since the newest count began.
    private var isNeeded = false
    /// Whether `task` waits after a count.
    private var isPausing = false
    /// Whether nobody wants the numbers of the count that runs.
    private var isDropped = false
    /// Cancels the task of the count that runs.
    private var cancelCount: (() -> Void)?
    private let pause: @Sendable () async throws -> Void

    init(pause: @escaping @Sendable () async throws -> Void) {
        self.pause = pause
    }

    /// Whether nothing has changed since the numbers shown last were counted.
    var isUpToDate: Bool { !isNeeded && (task == nil || isPausing) }

    /// - Parameters:
    ///   - count: Counts.
    ///   - show: Shows the numbers. It must not hold what owns this one, which would otherwise
    ///     stay in memory during the pause.
    func update<Numbers: Sendable>(
        _ count: @escaping @Sendable () async -> Numbers, show: @escaping @MainActor (Numbers) -> Void
    ) {
        isNeeded = true
        guard task == nil else {
            return
        }
        task = Task(priority: .utility) { [weak self, pause] in
            while await self?.countIfNeeded(count, show) == true {
                try? await pause()
            }
        }
    }

    /// Cancels the task of a count that runs, because something else goes first. What that count
    /// returns is shown, and the pause follows, as always.
    func interrupt() { cancelCount?() }

    /// Call it when nobody can see the numbers anymore, or when the next ones can't wait. A count that
    /// runs is finished, but its numbers aren't shown. After this, `update` counts at once, or as soon as
    /// that one is finished.
    func stop() {
        isNeeded = false
        isDropped = true
        if isPausing {
            isPausing = false
            // The pause may end only later. By then, another task may be there.
            task?.cancel()
            task = nil
        }
    }

    /// Returns false if nothing has changed since the last count. The task ends then, and the
    /// next change starts another one.
    private func countIfNeeded<Numbers: Sendable>(
        _ count: @escaping @Sendable () async -> Numbers, _ show: @MainActor (Numbers) -> Void
    ) async -> Bool {
        // `stop` has put this task aside, and what is noted here is about another one.
        guard !Task.isCancelled else {
            return false
        }
        isPausing = false
        while isNeeded {
            isNeeded = false
            isDropped = false
            // A task of its own, so that canceling it doesn't end the counts after it.
            let running = Task(priority: .utility) { await count() }
            cancelCount = { running.cancel() }
            let numbers = await running.value
            cancelCount = nil
            if !isDropped {
                show(numbers)
                isPausing = true
                return true
            }
        }
        task = nil
        return false
    }
}
