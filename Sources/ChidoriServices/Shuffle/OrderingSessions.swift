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
    /// came or left. The others keep their places.
    case afterChanges
    /// No folder of the population is being indexed anymore. Finds everything,
    /// and balances the whole order again if items were added since it was made.
    case indexingEnded
}

/// An ordering session as it was at one moment.
public struct OrderingUpdate: Sendable {
    public let session: OrderingSession
    /// Goes up whenever the order changes. Results that arrive one after the
    /// other on the main actor may have been overtaken on the way, so show one
    /// only if its revision is higher than the one shown.
    public let revision: Int
}

/// Keeps the ordering session of the open view (decision 0019, section 6).
public actor OrderingSessions {
    private(set) var lastRequest = 0

    public init(
        catalog: any ShuffleCatalog,
        writer: any CatalogWriter,
        makeSeed: @escaping @Sendable () -> ShuffleSeed
    ) {}

    public func start(
        _ population: Population,
        configuration: ShuffleConfiguration,
        seed: SeedChoice = .kept
    ) async throws -> OrderingUpdate {
        throw CatalogError.storageFailure // Not implemented yet.
    }

    public func refresh(_ reason: OrderingRefresh) async throws -> OrderingUpdate? {
        throw CatalogError.storageFailure // Not implemented yet.
    }

    public func close() {}
}
