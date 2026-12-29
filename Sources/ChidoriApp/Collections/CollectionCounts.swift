import Foundation
import Observation
import ChidoriDomain
import ChidoriServices

/// How many photos and videos each smart collection in the sidebar has.
///
/// With millions of photos, one count takes up to two seconds. So they are counted in the background,
/// one after the other, only those whose number may be wrong, and none while something else goes first
/// (`scope`). A number from before stays until the new one is there.
///
/// The photos of the open one stay when they no longer fit. So its number is about those that are
/// shown, and not about its rules.
@MainActor
@Observable
final class CollectionCounts {
    /// Which ones may be counted now, each case more than the one before.
    enum Scope: Int {
        case none
        /// Only the photos that are shown, which takes a moment.
        case open
        case all
    }

    /// The smart collection that is open, with the photos that are shown.
    struct Open {
        let id: Int64
        let itemIDs: [Int64]
    }

    /// By row. One that isn't counted yet, or can't be, has none. Neither has a collection folder.
    var numbers: [CollectionRowID: Int] = [:]

    /// Nil in previews, which have made-up numbers.
    @ObservationIgnored var service: CountPhotosOfCollections? {
        didSet { start() }
    }
    @ObservationIgnored var scope = Scope.all {
        didSet {
            if scope.rawValue < oldValue.rawValue { pacing.interrupt() }
            if scope != oldValue { start() }
        }
    }
    @ObservationIgnored var open: Open? {
        didSet {
            if let open, let oldValue, open.id == oldValue.id, sharesStorage(open.itemIDs, oldValue.itemIDs) {
                return
            }
            isOpenDue = open != nil
            if open != nil {
                // Other photos are in view, so their number doesn't wait for the pause.
                pacing.interrupt()
                pacing.stop()
            }
            start()
        }
    }
    /// The rows that the user sees now. They are counted first.
    @ObservationIgnored var rowsInView: () -> [CollectionRowID] = { [] }

    /// All smart collections, in the order of the list.
    @ObservationIgnored private var ids: [Int64] = []
    /// Those whose number may be wrong, or that have none yet. The open one waits here until another
    /// one opens.
    @ObservationIgnored private var due: Set<Int64> = []
    /// Those whose count was ended because something else went first, the oldest first. They go behind
    /// the others, so that a slow one that never gets to its end doesn't hold them up.
    @ObservationIgnored private var ended: [Int64] = []
    /// Whether the photos that are shown have to be counted.
    @ObservationIgnored private var isOpenDue = false
    /// What the numbers follow from. Without it, any change may matter.
    @ObservationIgnored private var bases: [Int64: CollectionCountBasis] = [:]
    @ObservationIgnored private let pacing: PacedCount

    // Counting all of them again.
    /// Those that become due once enough time has passed.
    @ObservationIgnored private var waiting: Set<Int64> = []
    @ObservationIgnored private var wait: Task<Void, Never>?
    /// How long each count took.
    @ObservationIgnored private var durations: [Int64: Duration] = [:]
    /// When all of them became due the last time.
    @ObservationIgnored private var lastTime: ContinuousClock.Instant?
    /// The same as for a comparison (`ComparisonPace`).
    private static let pauseFactor = 10
    /// Waits before all are counted again. A variable, so that a test doesn't have to.
    @ObservationIgnored var sleep: @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    /// The time by which counts are measured. A variable for the same reason.
    @ObservationIgnored var now: () -> ContinuousClock.Instant = { .now }

    /// - Parameter pause: Waits after counting, before what changed meanwhile is counted.
    init(pause: @escaping @Sendable () async throws -> Void) {
        pacing = PacedCount(pause: pause)
    }

    /// Whether nothing is left to count. Tests wait for it.
    var isUpToDate: Bool {
        pacing.task == nil && wait == nil && !isOpenDue && due.allSatisfy { $0 == open?.id }
    }

    // MARK: - What may make a number wrong

    /// The list has these now.
    func show(_ new: [Int64]) {
        guard new != ids else {
            return
        }
        due.formUnion(Set(new).subtracting(ids))
        for id in Set(ids).subtracting(new) {
            numbers[.collection(id)] = nil
            bases[id] = nil
            durations[id] = nil
            due.remove(id)
            waiting.remove(id)
        }
        ids = new
        start()
    }

    /// The user changed the labels, ratings or keywords of photos. A count that runs goes on. It may
    /// have read the catalog before, so that one is counted again later.
    func annotationsChanged(_ changes: ChangedAnnotations) {
        guard !changes.isEmpty else {
            return
        }
        due.formUnion(ids.filter { bases[$0]?.mayChange(after: changes) ?? true })
        start()
    }

    /// A smart collection has other rules now.
    func rulesChanged(of id: Int64) {
        due.formUnion(ids.filter { $0 == id || bases[$0]?.rules.keys.contains(id) ?? true })
        start()
    }

    /// Indexing or a check found something. That can matter to all of them.
    ///
    /// A check goes on for hours and can find something many times. So all are counted again only once
    /// ten times as long has passed as that takes. What the user changes doesn't wait for this.
    func photosChanged() {
        isOpenDue = open != nil
        waiting.formUnion(Set(ids).subtracting(due))
        start()
        guard !waiting.isEmpty, wait == nil else {
            return
        }
        let needed = durations.values.reduce(.zero, +) * Self.pauseFactor
        guard let lastTime, case let pause = needed - lastTime.duration(to: now()), pause > .zero else {
            countAll()
            return
        }
        wait = Task { [weak self, sleep] in
            try? await sleep(pause)
            self?.countAll()
        }
    }

    private func countAll() {
        wait = nil
        lastTime = now()
        due.formUnion(waiting)
        waiting = []
        start()
    }

    // MARK: - Counting

    /// Counts what is due, unless that is going on already.
    private func start() {
        guard let service, scope != .none, isOpenDue || scope == .all && !due.isEmpty else {
            return
        }
        pacing.update { [weak self] in await self?.countDue(using: service) } show: { _ in }
    }

    /// One after the other, until none is left that may be counted, or `pacing` cancels it.
    ///
    /// Each is counted once at most. One that becomes due again meanwhile waits for the next time, after
    /// the pause. Otherwise, steady labeling could have the first ones counted again and again, and the
    /// others never.
    private func countDue(using service: CountPhotosOfCollections) async {
        var counted: Set<Int64> = []
        while !Task.isCancelled, let next = takeNext(except: counted) {
            let began = now()
            let found: (number: Int, basis: CollectionCountBasis?)?
            do {
                if let shown = next.shown {
                    found = (try await service.execute(shown: shown), nil)
                } else {
                    let count = try await service.execute(next.id)
                    found = (count.photoCount, count.basis)
                }
            } catch {
                // Nobody knows the number, such as after a keyword was deleted that the rules name.
                found = nil
            }
            guard !Task.isCancelled else {
                // Also if it was finished just before: what goes first may have changed something.
                if next.shown != nil {
                    isOpenDue = open != nil
                } else if ids.contains(next.id) {
                    due.insert(next.id)
                    ended.append(next.id)
                }
                // What went first can be over by now.
                start()
                return
            }
            // It can be deleted by now, and another one can be open.
            guard ids.contains(next.id), next.shown == nil || open?.id == next.id else {
                continue
            }
            if next.shown == nil {
                counted.insert(next.id)
                bases[next.id] = found?.basis
                durations[next.id] = began.duration(to: now())
            }
            // Even the same number would update the list.
            if numbers[.collection(next.id)] != found?.number {
                numbers[.collection(next.id)] = found?.number
            }
        }
    }

    /// The open one first, then what the user sees, then all others, and at last those whose count was
    /// ended. It isn't due anymore from here on, so a change during its count makes it due again.
    private func takeNext(except counted: Set<Int64>) -> (id: Int64, shown: [Int64]?)? {
        if scope != .none, isOpenDue, let open {
            isOpenDue = false
            return (open.id, open.itemIDs)
        }
        guard scope == .all else {
            return nil
        }
        let inView = rowsInView().compactMap { row -> Int64? in
            if case .collection(let id) = row { id } else { nil }
        }
        let next = (inView + ids).filter { due.contains($0) && $0 != open?.id && !counted.contains($0) }
        guard let id = next.first(where: { !ended.contains($0) }) ?? ended.first(where: next.contains) else {
            return nil
        }
        due.remove(id)
        ended.removeAll { $0 == id }
        waiting.remove(id)
        // It may have other rules since, so until it is counted, any change matters to it.
        bases[id] = nil
        return (id, nil)
    }
}
