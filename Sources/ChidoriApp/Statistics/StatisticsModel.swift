import Foundation
import Observation
import ChidoriDomain

/// What the Statistics window shows while it reads, after a read, or when the read failed.
@MainActor
@Observable
final class StatisticsModel {
    enum Phase: Equatable {
        case loading
        case ready(StatisticsReport)
        case unreadable
    }

    private(set) var phase: Phase = .loading

    /// Reads the report away from the main thread, and keeps it only if this read still counts.
    /// Canceling the task (the window closed) leaves the phase as it was; the next opening
    /// starts a new read.
    func load(_ read: @Sendable () async throws -> StatisticsReport) async {
        phase = .loading
        do {
            let report = try await read()
            try Task.checkCancellation()
            phase = .ready(report)
        } catch is CancellationError {
            // The window closed while the catalog was being read.
        } catch {
            guard !Task.isCancelled else { return }
            phase = .unreadable
        }
    }
}
