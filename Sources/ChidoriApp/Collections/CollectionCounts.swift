import Observation
import ChidoriDomain
import ChidoriServices

/// How many photos and videos each smart collection in the sidebar has.
@MainActor
@Observable
final class CollectionCounts {
    /// Which ones may be counted now, each case more than the one before.
    enum Scope: Int {
        case none, open, all
    }

    /// The smart collection that is open, with the photos that are shown.
    struct Open {
        let id: Int64
        let itemIDs: [Int64]
    }

    /// By row.
    var numbers: [CollectionRowID: Int] = [:]
    @ObservationIgnored var service: CountPhotosOfCollections?
    @ObservationIgnored var scope = Scope.all
    @ObservationIgnored var open: Open?
    @ObservationIgnored var rowsInView: () -> [CollectionRowID] = { [] }
    @ObservationIgnored var sleep: @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    @ObservationIgnored var now: () -> ContinuousClock.Instant = { .now }

    init(pause: @escaping @Sendable () async throws -> Void) {}

    var isUpToDate: Bool { true }

    func show(_ new: [Int64]) {}
    func annotationsChanged(_ changes: ChangedAnnotations) {}
    func rulesChanged(of id: Int64) {}
    func photosChanged() {}
}
