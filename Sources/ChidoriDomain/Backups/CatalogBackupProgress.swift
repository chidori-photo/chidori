/// What chidori does in a backup, in this order. The Mac makes one copy for both places.
public enum CatalogBackupStep: String, CaseIterable, Sendable {
    /// Copies the catalog on the Mac and checks the copy. That takes seconds, and nobody counts
    /// how much of it is done.
    case preparing
    case sending
    /// Reads the backup back from the NAS and compares it.
    case readingBack
    case copyingToICloud

    var isOnNAS: Bool { self == .sending || self == .readingBack }

    /// About how many seconds it takes with a large catalog, if nobody knows better. What
    /// counts is how they compare: sending and reading back take equally long, and all others
    /// much less. Preparing took 19.8 seconds with 3.5 million photos
    /// (docs/benchmarks/catalog-check.md).
    fileprivate var assumedTime: Double {
        switch self {
        case .preparing: 20
        case .sending, .readingBack: 150
        case .copyingToICloud: 1
        }
    }
}

/// How far the running backup is.
public struct CatalogBackupProgress: Equatable, Sendable {
    public let step: CatalogBackupStep
    /// Of the whole backup, in every place it is for. At most 99, because it isn't over yet.
    public let percent: Int
    /// Nil if nobody can know it.
    public let timeLeft: TimeLeft?

    public init(step: CatalogBackupStep, percent: Int, timeLeft: TimeLeft? = nil) {
        self.step = step
        self.percent = percent
        self.timeLeft = timeLeft
    }
}

/// Works out how far a backup is, from what is done of each step.
///
/// Each step on the NAS has the share of the whole that it took last time, and the others a
/// small one. When one begins, the one before is done, and what is left of the whole is divided
/// among it and those after it. So the progress never goes back, also if steps are left out
/// (`giveUpNAS`).
public struct CatalogBackupMeter: Sendable {
    private struct Current {
        let step: CatalogBackupStep
        /// Where the step begins and ends in the whole.
        let start: Double
        let end: Double
        let began: Duration
    }

    private let lastTimes: [CatalogBackupStep: Double]
    /// The steps after the current one.
    private var next: [CatalogBackupStep]
    private var current: Current?
    private var times: [CatalogBackupStep: Double] = [:]
    /// How much of the whole is done, from 0 to 1.
    private var done = 0.0
    private var estimate = TimeLeftEstimate()

    /// - Parameters:
    ///   - steps: Those of this backup.
    ///   - lastTimes: What `timesOnNAS` was last time, or empty if nobody knows.
    public init(steps: Set<CatalogBackupStep> = [], lastTimes: [CatalogBackupStep: Double] = [:]) {
        next = CatalogBackupStep.allCases.filter(steps.contains)
        self.lastTimes = lastTimes
    }

    /// Does nothing if it is that step already.
    public mutating func begin(_ step: CatalogBackupStep, at time: Duration) {
        guard step != current?.step else {
            return
        }
        times = timesOnNAS(at: time)
        if let current {
            // Also if nobody could say how far it was.
            done = current.end
        }
        next.removeAll { $0 == step }
        let share = weight(step) / next.reduce(weight(step)) { $0 + weight($1) }
        current = Current(step: step, start: done, end: done + (1 - done) * share, began: time)
        advance(to: 0, at: time)
    }

    /// Notes how much of the current step is done, from 0 to 1.
    public mutating func advance(to part: Double, at time: Duration) {
        guard let current else {
            return
        }
        done = max(done, current.start + (current.end - current.start) * min(part, 1))
        // The steps on the Mac are over before their speed says anything, and it is another one.
        if current.step.isOnNAS {
            estimate.note(done: done, at: time)
        }
    }

    /// Ends the progress of the place on the NAS, which didn't get a backup. The other place
    /// can still get one.
    public mutating func giveUpNAS() {
        current = nil
        next.removeAll(where: \.isOnNAS)
    }

    /// How many seconds sending and reading back have taken so far. The other steps are so short
    /// that their times would change nothing about the bar.
    public func timesOnNAS(at time: Duration) -> [CatalogBackupStep: Double] {
        var times = self.times
        if let current, current.step.isOnNAS {
            times[current.step] = (time - current.began) / .seconds(1)
        }
        return times
    }

    /// Nil unless a step is being done.
    public func progress(at time: Duration) -> CatalogBackupProgress? {
        current.map { current in
            CatalogBackupProgress(
                step: current.step, percent: min(99, Int(done * 100)),
                timeLeft: current.step.isOnNAS ? estimate.timeLeft(at: time) : nil)
        }
    }

    /// At least a second, so that a step that took no time last time still has a place.
    private func weight(_ step: CatalogBackupStep) -> Double {
        max(1, lastTimes[step] ?? step.assumedTime)
    }
}
