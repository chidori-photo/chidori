/// What chidori does in a backup, in this order. The Mac makes one copy for both places.
public enum CatalogBackupStep: String, CaseIterable, Sendable {
    /// Copies the catalog on the Mac and checks the copy.
    case preparing
    case sending
    /// Reads the backup back from the NAS and compares it.
    case readingBack
    case copyingToICloud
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
public struct CatalogBackupMeter: Sendable {
    public init(steps: Set<CatalogBackupStep> = [], lastTimes: [CatalogBackupStep: Double] = [:]) {}

    public mutating func begin(_ step: CatalogBackupStep, at time: Duration) {}

    /// Notes how much of the current step is done, from 0 to 1.
    public mutating func advance(to part: Double, at time: Duration) {}

    public mutating func giveUpNAS() {}

    /// How many seconds sending and reading back have taken so far.
    public func timesOnNAS(at time: Duration) -> [CatalogBackupStep: Double] { [:] }

    /// Nil unless a step is being done.
    public func progress(at time: Duration) -> CatalogBackupProgress? { nil }
}
