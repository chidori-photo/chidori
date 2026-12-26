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
    private let pause: @Sendable () async throws -> Void

    init(pause: @escaping @Sendable () async throws -> Void) {
        self.pause = pause
    }

    /// - Parameter count: Counts, and shows the result. It must not hold what owns this one,
    ///   which would otherwise stay in memory during the pause.
    func update(_ count: @escaping @MainActor () async -> Void) {
        isNeeded = true
        guard task == nil else {
            return
        }
        task = Task(priority: .utility) { [weak self, pause] in
            while await self?.countIfNeeded(count) == true {
                try? await pause()
            }
        }
    }

    /// Returns false if nothing has changed since the last count. The task ends then, and the
    /// next change starts another one.
    private func countIfNeeded(_ count: @MainActor () async -> Void) async -> Bool {
        guard isNeeded else {
            task = nil
            return false
        }
        isNeeded = false
        await count()
        return true
    }
}
