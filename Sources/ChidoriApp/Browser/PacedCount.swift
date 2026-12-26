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

    /// Call it when nobody can see the numbers anymore. A count that runs is finished, because
    /// it can't be interrupted, but its numbers aren't shown. After this, `update` counts at
    /// once, or as soon as that one is finished.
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
        _ count: @Sendable () async -> Numbers, _ show: @MainActor (Numbers) -> Void
    ) async -> Bool {
        // `stop` has put this task aside, and what is noted here is about another one.
        guard !Task.isCancelled else {
            return false
        }
        isPausing = false
        while isNeeded {
            isNeeded = false
            isDropped = false
            let numbers = await count()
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
