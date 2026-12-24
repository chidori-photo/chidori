import ChidoriDomain
import ChidoriServices

/// What the browser needs for random order (decision 0019).
///
/// One value for all of it, so that tests and previews replace it as a whole.
struct ShuffleServices: Sendable {
    /// Keeps the random order of the open view. There is one window, so there is
    /// one of these.
    let sessions: OrderingSessions
    /// Knows the seeds of folders that were reshuffled.
    let catalog: any ShuffleCatalog
    /// Returns a random seed.
    let makeSeed: @Sendable () -> ShuffleSeed

    init(
        catalog: any ShuffleCatalog,
        settings: ShuffleSettingsStore,
        makeSeed: @escaping @Sendable () -> ShuffleSeed = {
            ShuffleSeed(rawValue: .random(in: 0 ... .max))
        }
    ) {
        sessions = OrderingSessions(
            catalog: catalog, seed: settings.seed(orSaving: makeSeed), saveSeed: { settings.save($0) },
            makeSeed: makeSeed)
        self.catalog = catalog
        self.makeSeed = makeSeed
    }

    /// The seed that a folder is shuffled with when it is opened. Don't call this
    /// on the main actor, because it reads the catalog.
    func seed(ofFolder folderID: Int64) throws -> ShuffleSeed {
        try catalog.shuffleSeed(ofFolder: folderID) ?? ShuffleSeed(derivedFromFolder: folderID)
    }
}
