import Foundation
import Observation
import ChidoriDomain
import ChidoriServices

/// When the next comparison may begin.
struct ComparisonPace {
    mutating func note(from start: ContinuousClock.Instant, to end: ContinuousClock.Instant) {}

    func pause(at now: ContinuousClock.Instant) -> Duration { .zero }
}

/// Whether the photos of the open smart collection are still those that its rules find.
@MainActor
@Observable
final class CollectionComparison {
    /// What Update would change, or nil if that is nothing or nobody knows yet.
    var changes: CollectionChanges?
    /// Whether nothing may have changed since the photos in view were compared or read.
    var isUpToDate: Bool { true }
    /// Waits before a comparison. A variable, so that a test doesn't have to.
    @ObservationIgnored var wait: @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
}

/// Update for an open smart collection.
extension AppModel {
    /// Whether Update would change something.
    var canUpdateCollection: Bool { false }

    func updateCollection() async {}

    func collectionMayHaveChanged(byUser: Bool) {}

    func compareCollectionAgain() {}
}
