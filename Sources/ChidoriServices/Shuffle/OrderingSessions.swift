import ChidoriDomain

/// Which seed a new shuffled session starts from. There is one for the whole app, not
/// one per folder.
public enum SeedChoice: Hashable, Sendable {
    /// The app's seed, or the new one of a reshuffle that isn't complete yet.
    case kept
    /// A new random one, which becomes the app's (Reshuffle).
    case new
    /// One the user entered, which becomes the app's.
    case given(ShuffleSeed)
}

/// Why an ordering session is refreshed, which decides how much is compared.
public enum OrderingRefresh: Hashable, Sendable {
    /// Photos are being indexed. Only finds items added since the last refresh,
    /// and is quick enough to run several times per second. A sorted order takes them
    /// in only now and then, because it has to be read as a whole for that.
    case whileIndexing
    /// Something may have changed, for example in a rescan. Finds all items that
    /// came or left. The others keep their places, also when indexing ends later,
    /// but in a sorted order an item moves if its name or date changed.
    /// Not for use while photos are being indexed: those it finds count as found by
    /// a rescan.
    case afterChanges
    /// No folder of the population is being indexed anymore. Finds everything,
    /// and balances the whole order again if indexing added most of the items: those found
    /// by `whileIndexing`, and those that only this comparison finds. Otherwise the order
    /// stays, and the next job begins to count anew (`OrderingSession.needsBalancing`).
    case indexingEnded
    /// The user wants to see what a smart collection finds now. The only reason that changes
    /// one, and only for those. Finds everything like `afterChanges`.
    case update
}

/// An ordering session as it was at one moment.
public struct OrderingUpdate: Sendable {
    public let session: OrderingSession
    /// Goes up whenever the order changes or the session is closed. Results that arrive one after the
    /// other on the main actor may have been overtaken on the way, so show one
    /// only if its revision is higher than the one shown.
    public let revision: Int
    /// Whether all photos were read for it. While photos are being indexed, a refresh may only look
    /// for new ones, and the order can still have others that are gone.
    public let hasReadAll: Bool
}

/// Keeps the ordering session of the open view, shuffled (decision 0019, section 6)
/// or sorted (decision 0022).
///
/// The rules about time are here, in an actor, and not in the app model: which
/// request counts if several overlap, and what waits for what. An actor lets only
/// one call at a time touch its state, so the rules hold wherever the calls come
/// from, and tests can check them without a window. Orders are worked out outside
/// the actor, so it can always take a new request or cancel an old one. The app
/// model only shows the newest `OrderingUpdate`.
///
/// - The newest `start` counts. It cancels whatever is still running.
/// - Only one order is worked out at a time. A new request first waits for the
///   canceled one to stop, which takes some milliseconds. So an older request
///   can't store or publish anything after a newer one, and the memory for
///   millions of items is needed only once.
/// - A new seed counts for every folder, and only once an order with it is complete.
/// - `refresh` never starts a session, and never holds one up. It changes that of a smart
///   collection only if the user asked for it.
/// - While photos are being indexed, a sorted order is read again only after a pause
///   that is much longer than the reading took. Otherwise a huge folder would keep
///   the disk and the processor busy all the time.
public actor OrderingSessions {
    /// A request for a new session.
    private struct Start {
        let population: Population
        let order: OrderingSession.Order
    }

    /// The last time the catalog sorted the current session.
    private struct Sorting {
        /// How many times as long as the sorting took the pause after it is.
        private static let pauseFactor = 10

        let duration: Duration
        let end: ContinuousClock.Instant

        func isLongAgo(at now: ContinuousClock.Instant) -> Bool {
            end.duration(to: now) >= duration * Self.pauseFactor
        }
    }

    /// A session that was worked out outside the actor.
    private struct Outcome {
        var session: OrderingSession
        var isChanged = true
        /// See `OrderingUpdate`.
        var hasReadAll = true
        /// Nil for a shuffled session.
        var lastSorting: Sorting?
    }

    /// A new seed whose order isn't complete yet.
    private struct UnfinishedReshuffle {
        let request: Int
        let seed: ShuffleSeed
    }

    /// The request that is being worked on.
    private struct Running {
        let request: Int
        /// Nil for a refresh.
        let start: Start?
        let task: Task<OrderingUpdate, any Error>
    }

    private let catalog: any ShuffleCatalog
    /// The app's seed, which counts for every folder. A new one takes its place in the
    /// same step in which its order becomes the current session.
    public private(set) var seed: ShuffleSeed
    /// The seed that the next order starts from, unless it gets another one: the app's, or
    /// the new one of a reshuffle that isn't complete yet.
    public var requestedSeed: ShuffleSeed { unfinishedReshuffle?.seed ?? seed }
    private let saveSeed: @Sendable (ShuffleSeed) -> Void
    private let makeSeed: @Sendable () -> ShuffleSeed
    private let now: @Sendable () -> ContinuousClock.Instant
    private let orderIsComplete: @Sendable () -> Void
    /// Replaced only by a newer `start`, and otherwise set to nil by the request
    /// itself, before its task ends.
    private var running: Running?
    /// Kept when its request is canceled, because another one usually follows.
    private var unfinishedReshuffle: UnfinishedReshuffle?
    private var current: OrderingUpdate?
    /// Belongs to `current`.
    private var lastSorting: Sorting?
    /// The request that started the current session.
    private var currentRequest = 0
    /// Requests are numbered in the order in which they arrive. Tests read this to
    /// know that a call has begun to wait.
    private(set) var lastRequest = 0
    private var lastRevision = 0

    /// - Parameters:
    ///   - seed: The saved seed.
    ///   - saveSeed: Saves a new seed. Called once the order with it is complete.
    ///   - makeSeed: Returns a random seed for `SeedChoice.new`.
    ///   - now: The time, by which sorting is measured. Not the time of day, because
    ///     that can be set back.
    ///   - orderIsComplete: Called outside the actor when the order of a new session is
    ///     complete, just before it counts. Only tests need it: they replace the request
    ///     at that moment.
    public init(
        catalog: any ShuffleCatalog,
        seed: ShuffleSeed,
        saveSeed: @escaping @Sendable (ShuffleSeed) -> Void,
        makeSeed: @escaping @Sendable () -> ShuffleSeed,
        now: @escaping @Sendable () -> ContinuousClock.Instant = { ContinuousClock.now },
        orderIsComplete: @escaping @Sendable () -> Void = {}
    ) {
        self.catalog = catalog
        self.seed = seed
        self.saveSeed = saveSeed
        self.makeSeed = makeSeed
        self.now = now
        self.orderIsComplete = orderIsComplete
    }

    /// Starts a new shuffled session, and returns it once its order is complete. Until
    /// then, and if it fails, the current session stays.
    ///
    /// The seed of a reshuffle counts only after its order is complete. If another
    /// request comes before that, it takes over the seed, because the user already
    /// asked for another order. It may be for another folder: the seed belongs to none.
    ///
    /// Canceling the calling task stops the work, but doesn't mean that the user
    /// gave up. So an app can cancel its old task and start a new one as usual, and
    /// a reshuffle isn't lost. If the user gives up, call `cancel()`.
    ///
    /// - Throws: `CancellationError` also if a newer request replaced this one.
    ///   Otherwise `CatalogError` or `ShuffleError`.
    public func start(
        _ population: Population,
        configuration: ShuffleConfiguration,
        seed: SeedChoice = .kept
    ) async throws -> OrderingUpdate {
        let seed = switch seed {
        case .kept: requestedSeed
        case .new: makeSeed()
        case let .given(given): given
        }
        return try await establish(
            Start(population: population, order: .shuffled(configuration, seed: seed)))
    }

    /// Starts a new sorted session, and returns it once its order is complete. Until
    /// then, and if it fails, the current session stays, as for a shuffled one.
    ///
    /// A reshuffle that isn't complete is given up, because the user chose something
    /// else than a random order.
    ///
    /// - Throws: `CancellationError` also if a newer request replaced this one.
    ///   Otherwise `CatalogError`.
    public func start(
        _ population: Population, sortedBy order: StoredSortOrder
    ) async throws -> OrderingUpdate {
        try await establish(Start(population: population, order: .sorted(order)))
    }

    private func establish(_ start: Start) async throws -> OrderingUpdate {
        lastRequest += 1
        let request = lastRequest
        // A request for a sorted order forgets a reshuffle that isn't complete.
        unfinishedReshuffle = if case let .shuffled(_, newSeed) = start.order, newSeed != seed {
            UnfinishedReshuffle(request: request, seed: newSeed)
        } else {
            nil
        }
        // Only now, so that a reshuffle canceled before it began isn't lost either.
        try Task.checkCancellation()
        let previous = running?.task
        previous?.cancel()
        // Nothing else can run in the actor until the next `await`, so `running`
        // is set before the task gets to look at it.
        let task = Task {
            // The error of the older request is for its own caller.
            _ = await previous?.result
            return try await finish(request) {
                let result = try await Self.newSession(
                    for: start, catalog: catalog, now: now, orderIsComplete: orderIsComplete)
                // Whoever replaces or closes this request cancels its task, also
                // if the order was already complete.
                try Task.checkCancellation()
                // From here on there is no `await`, so nothing can come between the
                // order and its seed.
                currentRequest = request
                if let seed = result.session.seed { use(seed) }
                return publish(result)
            }
        }
        running = Running(request: request, start: start, task: task)
        return try await Self.value(of: task)
    }

    /// Brings the current session up to date, and returns it. The revision only
    /// goes up if the order changed.
    ///
    /// Does nothing and returns nil if there is no session, or it has another
    /// population. So does one of a smart collection for any reason but `update`: its
    /// photos may no longer fit once the user labels them, and nothing is to move then.
    /// The user may have opened another folder since the refresh was
    /// asked for, and that one may still be being indexed.
    ///
    /// If an order is still being worked out, this waits for it. If a newer
    /// `start` interrupts it, it waits for that too, so what a refresh was asked
    /// to notice is never lost. Neither is what `whileIndexing` leaves out of a sorted
    /// order because it was sorted just before: the next refresh finds it again.
    public func refresh(
        _ reason: OrderingRefresh, of population: Population
    ) async throws -> OrderingUpdate? {
        lastRequest += 1
        let request = lastRequest
        while true {
            // Another request may have begun while this one was waiting.
            while let running {
                _ = await running.task.result
            }
            try Task.checkCancellation()
            guard let current, current.session.population == population,
                  (population.source.collectionID != nil) == (reason == .update) else { return nil }
            // A session that was requested later has read the catalog later too.
            if currentRequest > request { return current }

            let task = Task {
                try await finish(request) {
                    let result = try await Self.refreshed(
                        current.session, reason, lastSorting: lastSorting, catalog: catalog, now: now)
                    try Task.checkCancellation()
                    return publish(result)
                }
            }
            running = Running(request: request, start: nil, task: task)
            do {
                return try await Self.value(of: task)
            } catch is CancellationError where !Task.isCancelled {
                continue // Not canceled by the caller, so by a newer request.
            }
        }
    }

    /// Makes a seed the app's at once. Only for a time when no folder is open: with an
    /// open one, `start` replaces the seed together with the order.
    public func use(_ newSeed: ShuffleSeed) {
        guard newSeed != seed else { return }
        seed = newSeed
        saveSeed(newSeed)
    }

    /// Ends the session, because nothing shows its order anymore. An unfinished request
    /// throws `CancellationError`.
    ///
    /// A reshuffle that isn't complete is given up, as by `cancel()`: no order with its
    /// seed was ever there. To show another folder in random order, call `start` without
    /// this, and the reshuffle goes on there. A complete one keeps its seed.
    ///
    /// - Returns: A revision higher than that of any earlier result. Remember it as
    ///   the one shown, and a result that is still on its way is dropped by the same
    ///   rule as any other late one.
    @discardableResult
    public func close() -> Int {
        cancel()
        running?.task.cancel()
        current = nil
        lastSorting = nil
        lastRevision += 1
        return lastRevision
    }

    /// Gives up the session that is being worked out, because the user canceled it.
    /// Its request throws `CancellationError`, the current session stays, and the
    /// seed of a reshuffle is forgotten. A refresh isn't affected.
    ///
    /// - Returns: The current session. It is the one that was to be given up if that was
    ///   complete just before, even if its request hasn't returned yet.
    @discardableResult
    public func cancel() -> OrderingUpdate? {
        unfinishedReshuffle = nil
        if let running, running.start != nil { running.task.cancel() }
        return current
    }

    // MARK: State

    /// Runs the work of a request, and marks it as finished before its task ends.
    /// So a waiting call never sees a request that is over as still running.
    private func finish(
        _ request: Int,
        _ work: () async throws -> OrderingUpdate
    ) async throws -> OrderingUpdate {
        // `defer` runs when the function ends, also when it throws.
        defer {
            if running?.request == request { running = nil }
            // Complete or failed. After a cancellation, another request may follow.
            if !Task.isCancelled, unfinishedReshuffle?.request == request {
                unfinishedReshuffle = nil
            }
        }
        do {
            return try await work()
        } catch {
            // Nobody needs to know why a request failed that no longer counts.
            throw Task.isCancelled ? CancellationError() : error
        }
    }

    private func publish(_ outcome: Outcome) -> OrderingUpdate {
        if outcome.isChanged { lastRevision += 1 }
        let update = OrderingUpdate(
            session: outcome.session, revision: lastRevision, hasReadAll: outcome.hasReadAll)
        current = update
        lastSorting = outcome.lastSorting
        return update
    }

    /// Waits for a task, and cancels it if the caller is canceled. A `Task` made
    /// in a function doesn't notice that by itself.
    private static func value(of task: Task<OrderingUpdate, any Error>) async throws -> OrderingUpdate {
        try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
    }

    // MARK: Work outside the actor

    /// Reads and orders a population. `@concurrent` runs it on Swift's shared
    /// threads, neither in the actor nor on the main thread.
    @concurrent
    private static func newSession(
        for start: Start,
        catalog: any ShuffleCatalog,
        now: @Sendable () -> ContinuousClock.Instant,
        orderIsComplete: @Sendable () -> Void
    ) async throws -> Outcome {
        try Task.checkCancellation()
        let outcome: Outcome
        switch start.order {
        case let .sorted(order):
            let (read, sorting) = try await sortedItemIDs(of: start.population, by: order, catalog, now)
            outcome = Outcome(
                session: OrderingSession(of: start.population, read: read, sortedBy: order),
                lastSorting: sorting)
        case let .shuffled(configuration, seed):
            outcome = Outcome(
                session: try await shuffledSession(start.population, configuration, seed, catalog))
        }
        orderIsComplete()
        return outcome
    }

    /// The session with the changes since it was last read, and whether its order
    /// is different now.
    @concurrent
    private static func refreshed(
        _ session: OrderingSession,
        _ reason: OrderingRefresh,
        lastSorting: Sorting?,
        catalog: any ShuffleCatalog,
        now: @Sendable () -> ContinuousClock.Instant
    ) async throws -> Outcome {
        var result = Outcome(session: session, isChanged: false, lastSorting: lastSorting)
        func read(newerThan itemID: Int64? = nil) throws -> PopulationItemIDs {
            try catalog.itemIDs(
                of: session.population, newerThan: itemID,
                checkCancellation: Task.checkCancellation)
        }

        switch session.order {
        case let .sorted(order):
            if reason == .whileIndexing {
                let newer = try read(newerThan: session.lastItemID)
                // Only remembers how far it read, and with new items not even that.
                _ = try result.session.append(newer)
                let isTooEarly = lastSorting.map { !$0.isLongAgo(at: now()) } ?? false
                if newer.itemIDs.isEmpty || isTooEarly {
                    result.hasReadAll = false
                    return result
                }
            }
            let (all, sorting) = try await sortedItemIDs(of: session.population, by: order, catalog, now)
            result.isChanged = try result.session.match(all, afterIndexing: reason != .afterChanges)
            result.lastSorting = sorting
        case .shuffled where reason == .whileIndexing:
            result.isChanged = try result.session.append(
                read(newerThan: session.lastItemID), checkCancellation: Task.checkCancellation)
            result.hasReadAll = false
        case .shuffled where reason == .update:
            // `itemIDs` can't be interrupted before it finds the first item, which can take a
            // second. In which order they come doesn't matter.
            result.isChanged = try result.session.match(
                try await catalog.sortedItemIDs(of: session.population, by: .filename),
                afterIndexing: false, checkCancellation: Task.checkCancellation)
        case let .shuffled(configuration, seed):
            // If the order is made again anyway, there is nothing to compare.
            if reason == .afterChanges || !session.needsBalancing {
                result.isChanged = try result.session.match(
                    read(), afterIndexing: reason == .indexingEnded,
                    checkCancellation: Task.checkCancellation)
            }
            guard reason == .indexingEnded else { return result }
            if result.session.needsBalancing {
                result.session = try await shuffledSession(session.population, configuration, seed, catalog)
                result.isChanged = true
            } else {
                result.session.settle()
            }
        }
        return result
    }

    /// Lets the catalog sort a population, and measures how long that takes.
    private static func sortedItemIDs(
        of population: Population,
        by order: StoredSortOrder,
        _ catalog: any ShuffleCatalog,
        _ now: @Sendable () -> ContinuousClock.Instant
    ) async throws -> (PopulationItemIDs, Sorting) {
        let start = now()
        let read = try await catalog.sortedItemIDs(of: population, by: order)
        let end = now()
        return (read, Sorting(duration: start.duration(to: end), end: end))
    }

    private static func shuffledSession(
        _ population: Population,
        _ configuration: ShuffleConfiguration,
        _ seed: ShuffleSeed,
        _ catalog: any ShuffleCatalog
    ) async throws -> OrderingSession {
        try OrderingSession(
            of: population,
            read: await catalog.shuffleInput(
                of: population, for: configuration, checkCancellation: Task.checkCancellation),
            configuration: configuration,
            seed: seed,
            checkCancellation: Task.checkCancellation)
    }
}
