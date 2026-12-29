/// The photos in one view that the user waits for, and which of them already for long. Those get a
/// symbol, so that their plain area doesn't look like a gray photo (The Calm Loading Rule in
/// docs/design/grid.md).
///
/// It goes by the photo and not by its cell, because a refresh gives the photos other cells.
/// All of them share one timer, which runs only while there is one that waits but not for long yet.
@MainActor
final class WaitingPhotos {
    private static let longWait: Duration = .seconds(1)
    /// The least time between two looks at them. While the user scrolls, photos begin to wait all the
    /// time, and this way they get their symbols together and not one by one.
    private static let pause: Duration = .milliseconds(250)

    /// Since when those wait that don't wait for long yet.
    private var starts: [Int64: ContinuousClock.Instant] = [:]
    private var longWaiting: Set<Int64> = []
    private var timer: Task<Void, Never>?
    /// Runs when some have waited for long.
    var onLongWait: () -> Void = {}
    /// The time, and a pause. Variables, so that a test can have a clock of its own.
    var now: () -> ContinuousClock.Instant = { .now }
    var sleep: @MainActor (Duration) async -> Void = { try? await Task.sleep(for: $0) }

    /// Whether the timer runs.
    var isTiming: Bool { timer != nil }

    func isWaitingLong(_ itemID: Int64) -> Bool {
        longWaiting.contains(itemID)
    }

    /// Does nothing for a photo that is waited for already.
    func begin(_ itemID: Int64) {
        guard starts[itemID] == nil, !longWaiting.contains(itemID) else {
            return
        }
        starts[itemID] = now()
        startTimer(for: Self.longWait)
    }

    func end(_ itemID: Int64) {
        starts.removeValue(forKey: itemID)
        longWaiting.remove(itemID)
    }

    /// Forgets all others, because the user no longer sees them.
    func keep(only itemIDs: Set<Int64>) {
        for itemID in starts.keys where !itemIDs.contains(itemID) {
            starts.removeValue(forKey: itemID)
        }
        longWaiting.formIntersection(itemIDs)
    }

    func stop() {
        timer?.cancel()
        timer = nil
        starts.removeAll()
        longWaiting.removeAll()
    }

    private func startTimer(for duration: Duration) {
        guard timer == nil else {
            return
        }
        timer = Task { [weak self, sleep] in
            await sleep(duration)
            guard !Task.isCancelled else {
                return
            }
            self?.look()
        }
    }

    private func look() {
        timer = nil
        let now = self.now()
        let due = starts.filter { now - $0.value >= Self.longWait }.keys
        if !due.isEmpty {
            due.forEach { starts.removeValue(forKey: $0) }
            longWaiting.formUnion(due)
            onLongWait()
        }
        if let first = starts.values.min() {
            startTimer(for: max(Self.longWait - (now - first), Self.pause))
        }
    }
}
