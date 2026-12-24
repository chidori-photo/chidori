import ChidoriDomain

/// Which seed a new ordering session starts from.
public enum SeedChoice: Hashable, Sendable {
    /// The folder's own: the one it got when it was last reshuffled, or else the
    /// one derived from its ID.
    case kept
    /// A new random one, which becomes the folder's own (Reshuffle).
    case new
    /// One the user entered, which becomes the folder's own.
    case given(ShuffleSeed)
}

/// Why an ordering session is refreshed, which decides how much is compared.
public enum OrderingRefresh: Hashable, Sendable {
    /// Photos are being indexed. Only finds items added since the last refresh,
    /// and is quick enough to run several times per second.
    case whileIndexing
    /// Something may have changed, for example in a rescan. Finds all items that
    /// came or left. The others keep their places, also when indexing ends later.
    /// Not for use while photos are being indexed: those it finds count as found by
    /// a rescan.
    case afterChanges
    /// No folder of the population is being indexed anymore. Finds everything,
    /// and balances the whole order again if indexing added items: those found by
    /// `whileIndexing`, and those that only this comparison finds.
    case indexingEnded
}

/// An ordering session as it was at one moment.
public struct OrderingUpdate: Sendable {
    public let session: OrderingSession
    /// Goes up whenever the order changes or the session is closed. Results that arrive one after the
    /// other on the main actor may have been overtaken on the way, so show one
    /// only if its revision is higher than the one shown.
    public let revision: Int
}

/// Keeps the ordering session of the open view (decision 0019, section 6).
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
/// - `refresh` never starts a session, and never holds one up.
public actor OrderingSessions {
    /// A request for a new session.
    private struct Start {
        let population: Population
        let configuration: ShuffleConfiguration
        /// Set if this is a reshuffle, or follows one that wasn't finished.
        let newSeed: ShuffleSeed?
    }

    /// A new seed whose order isn't complete yet.
    private struct UnfinishedReshuffle {
        let request: Int
        let folderID: Int64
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
    private let writer: any CatalogWriter
    private let makeSeed: @Sendable () -> ShuffleSeed
    /// Replaced only by a newer `start`, and otherwise set to nil by the request
    /// itself, before its task ends.
    private var running: Running?
    /// Kept when its request is canceled, because another one usually follows.
    private var unfinishedReshuffle: UnfinishedReshuffle?
    private var current: OrderingUpdate?
    /// The request that started the current session.
    private var currentRequest = 0
    /// Requests are numbered in the order in which they arrive. Tests read this to
    /// know that a call has begun to wait.
    private(set) var lastRequest = 0
    private var lastRevision = 0

    /// - Parameter makeSeed: Returns a random seed for `SeedChoice.new`.
    public init(
        catalog: any ShuffleCatalog,
        writer: any CatalogWriter,
        makeSeed: @escaping @Sendable () -> ShuffleSeed,
        now: @escaping @Sendable () -> ContinuousClock.Instant = { ContinuousClock.now }
    ) {
        self.catalog = catalog
        self.writer = writer
        self.makeSeed = makeSeed
    }

    /// Starts a new session, and returns it once its order is complete. Until
    /// then, and if it fails, the current session stays.
    ///
    /// The seed of a reshuffle is stored only after its order is complete. If
    /// another request for the same folder comes before that, it takes over the
    /// seed, because the user already asked for another order.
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
        let folderID = population.folderID
        let newSeed: ShuffleSeed? = switch seed {
        case .kept: unfinishedReshuffle?.folderID == folderID ? unfinishedReshuffle?.seed : nil
        case .new: makeSeed()
        case let .given(given): given
        }
        let start = Start(population: population, configuration: configuration, newSeed: newSeed)
        lastRequest += 1
        let request = lastRequest
        // `map` makes nil from nil: a request for another folder forgets the seed.
        unfinishedReshuffle = newSeed.map {
            UnfinishedReshuffle(request: request, folderID: folderID, seed: $0)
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
                let session = try await Self.establish(start, catalog: self.catalog, writer: self.writer)
                // Whoever replaces or closes this request cancels its task, also
                // if the order was already complete.
                try Task.checkCancellation()
                currentRequest = request
                return publish(session)
            }
        }
        running = Running(request: request, start: start, task: task)
        return try await Self.value(of: task)
    }

    public func start(
        _ population: Population, sortedBy order: StoredSortOrder
    ) async throws -> OrderingUpdate {
        try await start(population, configuration: .uniform)
    }

    /// Brings the current session up to date, and returns it. The revision only
    /// goes up if the order changed.
    ///
    /// Does nothing and returns nil if there is no session or it has another
    /// population. The user may have opened another folder since the refresh was
    /// asked for, and that one may still be being indexed.
    ///
    /// If an order is still being worked out, this waits for it. If a newer
    /// `start` interrupts it, it waits for that too, so what a refresh was asked
    /// to notice is never lost.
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
            guard let current, current.session.population == population else { return nil }
            // A session that was requested later has read the catalog later too.
            if currentRequest > request { return current }

            let task = Task {
                try await finish(request) {
                    let (session, isChanged) = try await Self.refreshed(
                        current.session, reason, catalog: self.catalog)
                    try Task.checkCancellation()
                    return publish(session, isChanged: isChanged)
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

    /// Ends the session, because the view shows another sort order or folder. An
    /// unfinished request throws `CancellationError`.
    ///
    /// - Returns: A revision higher than that of any earlier result. Remember it as
    ///   the one shown, and a result that is still on its way is dropped by the same
    ///   rule as any other late one.
    @discardableResult
    public func close() -> Int {
        cancel()
        running?.task.cancel()
        current = nil
        lastRevision += 1
        return lastRevision
    }

    /// Gives up the session that is being worked out, because the user canceled it.
    /// Its request throws `CancellationError`, the current session stays, and the
    /// seed of a reshuffle is forgotten. A refresh isn't affected.
    public func cancel() {
        unfinishedReshuffle = nil
        if let running, running.start != nil { running.task.cancel() }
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

    private func publish(_ session: OrderingSession, isChanged: Bool = true) -> OrderingUpdate {
        if isChanged { lastRevision += 1 }
        let update = OrderingUpdate(session: session, revision: lastRevision)
        current = update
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

    /// Reads and shuffles a population. `@concurrent` runs it on Swift's shared
    /// threads, neither in the actor nor on the main thread.
    @concurrent
    private static func establish(
        _ start: Start,
        catalog: any ShuffleCatalog,
        writer: any CatalogWriter
    ) async throws -> OrderingSession {
        try Task.checkCancellation()
        let folderID = start.population.folderID
        let seed = try start.newSeed
            ?? catalog.shuffleSeed(ofFolder: folderID)
            ?? ShuffleSeed(derivedFromFolder: folderID)
        let session = try newSession(start.population, start.configuration, seed, catalog)
        if start.newSeed != nil {
            // The last steps of a new session can't be interrupted.
            try Task.checkCancellation()
            try writer.setShuffleSeed(seed, ofFolder: folderID)
        }
        return session
    }

    /// The session with the changes since it was last read, and whether its order
    /// is different now.
    @concurrent
    private static func refreshed(
        _ session: OrderingSession,
        _ reason: OrderingRefresh,
        catalog: any ShuffleCatalog
    ) async throws -> (OrderingSession, isChanged: Bool) {
        var session = session
        func read(newerThan itemID: Int64? = nil) throws -> PopulationItemIDs {
            try catalog.itemIDs(
                of: session.population, newerThan: itemID,
                checkCancellation: Task.checkCancellation)
        }

        if reason == .whileIndexing {
            let isChanged = try session.append(
                read(newerThan: session.lastItemID), checkCancellation: Task.checkCancellation)
            return (session, isChanged)
        }
        var isChanged = false
        // If the order is made again anyway, there is nothing to compare.
        if reason == .afterChanges || !session.needsBalancing {
            isChanged = try session.match(
                read(), afterIndexing: reason == .indexingEnded,
                checkCancellation: Task.checkCancellation)
        }
        if reason == .indexingEnded, session.needsBalancing,
           case let .shuffled(configuration, seed) = session.order {
            session = try newSession(
                session.population, configuration, seed, catalog)
            isChanged = true
        }
        return (session, isChanged)
    }

    private static func newSession(
        _ population: Population,
        _ configuration: ShuffleConfiguration,
        _ seed: ShuffleSeed,
        _ catalog: any ShuffleCatalog
    ) throws -> OrderingSession {
        try OrderingSession(
            of: population,
            read: catalog.shuffleInput(
                of: population, for: configuration, checkCancellation: Task.checkCancellation),
            configuration: configuration,
            seed: seed,
            checkCancellation: Task.checkCancellation)
    }
}
