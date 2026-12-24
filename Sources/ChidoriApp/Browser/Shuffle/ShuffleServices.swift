import ChidoriDomain
import ChidoriServices

/// What the browser needs for random order (decision 0019).
///
/// One value for all of it, so that tests and previews replace it as a whole.
struct ShuffleServices: Sendable {
    /// Keeps the random order of the open view, and the seed for all folders. There is
    /// one window, so there is one of these.
    let sessions: OrderingSessions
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
        self.makeSeed = makeSeed
    }
}
