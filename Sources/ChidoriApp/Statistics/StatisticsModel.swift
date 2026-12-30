import Foundation
import Observation
import ChidoriDomain

/// What the Statistics window shows while it reads, after a read, or when the read failed.
@MainActor
@Observable
final class StatisticsModel {
    enum Phase: Equatable {
        case loading
        /// - Parameter asOf: When the read began that these numbers are from.
        case ready(StatisticsReport, asOf: Date)
        case unreadable
    }

    private(set) var phase: Phase = .loading
    /// Whether new numbers are being worked out while the old ones are shown.
    private(set) var isUpdating = false
    /// Whether that failed the last time, so that the old ones are still shown.
    private(set) var couldNotUpdate = false
    /// Tells the newest read from one that was canceled for it and ends later.
    private var newestRead = 0

    /// Reads the report away from the main thread, and keeps it only if this read still counts.
    /// Canceling the task (the window closed) leaves the phase as it was; the next opening
    /// starts a new read. Numbers that are there already stay until the new ones are.
    func load(at now: Date, _ read: @Sendable () async throws -> StatisticsReport) async {
        newestRead += 1
        let id = newestRead
        let hasReport = if case .ready = phase { true } else { false }
        if !hasReport { phase = .loading }
        isUpdating = hasReport
        couldNotUpdate = false
        defer {
            if id == newestRead { isUpdating = false }
        }
        do {
            let report = try await read()
            try Task.checkCancellation()
            phase = .ready(report, asOf: now)
        } catch is CancellationError {
            // The window closed while the catalog was being read.
        } catch {
            guard !Task.isCancelled else { return }
            if hasReport { couldNotUpdate = true } else { phase = .unreadable }
        }
    }
}
