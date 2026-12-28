import ChidoriDomain
import ChidoriServices

/// What the browser needs for random order (decision 0019).
///
/// One value for all of it, so that tests and previews replace it as a whole.
struct ShuffleServices: Sendable {
    /// Keeps the random order of the open view, and the seed for all folders. There is
    /// one window, so there is one of these, from opening chidori until it quits.
    let sessions: OrderingSessions
    /// Returns a random seed.
    let makeSeed: @Sendable () -> ShuffleSeed

    /// - Parameter seed: The one that chidori begins with. It isn't saved anywhere, so each
    ///   launch has another one.
    init(
        catalog: any ShuffleCatalog,
        seed: ShuffleSeed,
        makeSeed: @escaping @Sendable () -> ShuffleSeed = { .random() }
    ) {
        sessions = OrderingSessions(catalog: catalog, seed: seed, makeSeed: makeSeed)
        self.makeSeed = makeSeed
    }
}

extension ShuffleSeed {
    /// Here and not in the domain, which gets everything random from outside.
    static func random() -> ShuffleSeed {
        ShuffleSeed(rawValue: .random(in: 0 ... .max))
    }
}
