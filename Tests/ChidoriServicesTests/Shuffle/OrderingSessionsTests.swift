// Covers seeds and open shuffles in features/browsing/shuffle.feature.
import Foundation
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriPersistence

private let byFolder = ShuffleConfiguration.stratified(by: .folder)

@Test func aShuffleIsTheSameAfterTheCatalogIsOpenedAgain() async throws {
    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("chidori-shuffle-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let path = directory.appendingPathComponent("catalog.sqlite").path
    let strength = try #require(ShuffleStrength(0.5))
    let configurations: [ShuffleConfiguration] = [
        .uniform, byFolder, .weighted(by: .kind, strength: strength),
        .distributed(by: .captureYear), .hierarchical(),
    ]
    /// The orders of Trip with Day, and of Other, after a restart. Returns the seed
    /// that the next one finds, too.
    func orders(
        savedSeed: ShuffleSeed, reshuffling: Bool = false
    ) async throws -> (orders: [[Int64]], savedSeed: ShuffleSeed) {
        let library = try ShuffledLibrary(CatalogDatabase(path: path), seed: savedSeed)
        if reshuffling {
            _ = try await library.sessions.start(library.whole, configuration: .uniform, seed: .new)
        }
        var orders: [[Int64]] = []
        for configuration in configurations {
            for population in [library.whole, Population(folderID: library.other.id)] {
                let update = try await library.sessions.start(population, configuration: configuration)
                #expect(await update.session.seed == library.sessions.seed)
                orders.append(update.itemIDs)
            }
        }
        return (orders, library.savedSeed)
    }
    let seed = ShuffleSeed(rawValue: 7)
    do {
        let library = try ShuffledLibrary(CatalogDatabase(path: path))
        try library.add(30, to: library.trip)
        try library.add(20, to: library.day)
        try library.add(20, to: library.other)
    }

    let first = try await orders(savedSeed: seed)
    #expect(first.savedSeed == seed)
    #expect(try await orders(savedSeed: seed).orders == first.orders)

    let reshuffled = try await orders(savedSeed: seed, reshuffling: true)
    #expect(reshuffled.savedSeed.rawValue == 1_000)
    #expect(try await orders(savedSeed: reshuffled.savedSeed).orders == reshuffled.orders)
    for (new, old) in zip(reshuffled.orders, first.orders) {
        // Only Trip was reshuffled, but that counts for Other too.
        #expect(new != old)
        #expect(new.sorted() == old.sorted())
    }

    // Entering the seed from before brings back both.
    let library = try ShuffledLibrary(CatalogDatabase(path: path), seed: reshuffled.savedSeed)
    let trip = try await library.sessions.start(library.whole, configuration: .uniform, seed: .given(seed))
    let other = try await library.sessions.start(
        Population(folderID: library.other.id), configuration: .uniform)
    #expect([trip.itemIDs, other.itemIDs] == Array(first.orders.prefix(2)))
}

@Test(arguments: [ShuffleConfiguration.uniform, .stratified(by: .captureYear)])
func foldersOfTheSameSizeAreShuffledDifferentlyAlsoAfterARestart(
    configuration: ShuffleConfiguration
) async throws {
    let library = try ShuffledLibrary()
    let folders = [library.trip, library.other]
    for folder in folders {
        for number in 10..<34 {
            // Both have the same names, and the same photos of 1970 and 1971.
            try library.put(
                "\(number).jpg", in: folder,
                captureDate: number.isMultiple(of: 2) ? 0 : 400 * 86_400_000)
        }
    }
    /// For each place in the order of a folder, which of its photos by name is there.
    func patterns(_ sessions: OrderingSessions) async throws -> [[Int?]] {
        var patterns: [[Int?]] = []
        for folder in folders {
            let population = Population(folderID: folder.id)
            let update = try await sessions.start(population, configuration: configuration)
            #expect(update.session.seed == library.savedSeed)
            let byName = try library.sorted(population, by: .filename)
            patterns.append(update.itemIDs.map { byName.firstIndex(of: $0) })
        }
        return patterns
    }

    let shown = try await patterns(library.sessions)
    #expect(shown[0] != shown[1])
    #expect(Set(shown[0]) == Set(shown[1]))
    let restarted = try ShuffledLibrary(library.catalog, seed: library.savedSeed)
    #expect(try await patterns(restarted.sessions) == shown)
}

@Test func reshufflingTakesANewOrAGivenSeed() async throws {
    let library = try ShuffledLibrary()
    try library.add(20, to: library.trip)
    func start(_ seed: SeedChoice, _ population: Population) async throws -> OrderingUpdate {
        try await library.sessions.start(population, configuration: .uniform, seed: seed)
    }
    let first = try await start(.kept, library.own)
    #expect(first.session.seed?.rawValue == 500)
    #expect(library.savedSeed.rawValue == 500)

    let new = try await start(.new, library.own)
    #expect(new.session.seed?.rawValue == 1_000)
    #expect(library.savedSeed.rawValue == 1_000)
    #expect(new.itemIDs != first.itemIDs)

    let given = try await start(.given(ShuffleSeed(rawValue: .max)), library.own)
    #expect(given.session.seed?.rawValue == .max)
    #expect(library.savedSeed.rawValue == .max)

    // Showing the subfolders, another folder or another strategy keeps the seed.
    #expect(try await start(.kept, library.whole).session.seed?.rawValue == .max)
    #expect(try await start(.kept, Population(folderID: library.other.id))
        .session.seed?.rawValue == .max)
    #expect(try await library.sessions.start(library.own, configuration: byFolder)
        .session.seed?.rawValue == .max)
    #expect([first, new, given].map(\.revision) == [1, 2, 3])
}

@Test(arguments: [true, false])
func photosStayInPlaceWhileMoreAreIndexedAndAreBalancedAtTheEnd(isEmptyAtFirst: Bool) async throws {
    let library = try ShuffledLibrary()
    if !isEmptyAtFirst { try library.add(3, to: library.trip) }
    let first = try await library.sessions.start(library.whole, configuration: byFolder)
    #expect(first.itemIDs.count == (isEmptyAtFirst ? 0 : 3))

    var shown = first
    for (count, folder) in [(40, library.trip), (0, library.trip), (4, library.day), (30, library.trip)] {
        let added = try library.add(count, to: folder)
        let update = try #require(try await library.sessions.refresh(.whileIndexing, of: library.whole))
        #expect(update.itemIDs.starts(with: shown.itemIDs))
        #expect(update.itemIDs.dropFirst(shown.itemIDs.count).sorted() == added)
        // Without new photos, there is nothing to show.
        #expect((update.revision > shown.revision) == !added.isEmpty)
        #expect(!update.hasReadAll, "photos can be gone that are still in it")
        shown = update
    }

    let end = try #require(try await library.sessions.refresh(.indexingEnded, of: library.whole))
    #expect(end.revision > shown.revision)
    #expect(first.hasReadAll && end.hasReadAll)
    #expect(end.itemIDs.sorted() == shown.itemIDs.sorted())
    #expect(end.itemIDs == (try await library.freshOrder(library.whole, byFolder)))
    // Balanced: the 4 photos of Day are in the first 4 rounds of 2 folders.
    let inDay = Set(try library.catalog.mediaItems(inFolder: library.day.id).map(\.id))
    #expect(inDay.isSubset(of: end.itemIDs.prefix(8)))

    // Nothing was added since, so the end of another index run moves nothing.
    let again = try #require(try await library.sessions.refresh(.indexingEnded, of: library.whole))
    #expect(again.revision == end.revision)
    #expect(again.itemIDs == end.itemIDs)
}

/// While photos are being indexed, a refresh only finds new ones.
@Test func photosThatMoveAreNoticedWhenIndexingEnds() async throws {
    let library = try ShuffledLibrary()
    let trip = try library.add(20, to: library.trip)
    let other = try library.add(5, to: library.other)
    let first = try await library.sessions.start(library.whole, configuration: byFolder)
    // One moves out, one moves in with its old ID, and one moves within.
    try library.move(trip[0], to: library.other)
    try library.move(other[0], to: library.day)
    try library.move(trip[1], to: library.day)

    let during = try #require(try await library.sessions.refresh(.whileIndexing, of: library.whole))
    #expect(during.itemIDs == first.itemIDs)
    #expect(during.revision == first.revision)

    let end = try #require(try await library.sessions.refresh(.indexingEnded, of: library.whole))
    #expect(end.itemIDs == first.itemIDs.filter { $0 != trip[0] } + [other[0]])
}

@Test(arguments: [1, 100, 101])
func photosAreOnlyShuffledAgainIfMostAreNewWhenIndexingEnds(count: Int) async throws {
    let library = try ShuffledLibrary()
    try library.add(100, to: library.trip)
    let first = try await library.sessions.start(library.whole, configuration: byFolder)
    let added = try library.add(count, to: library.day)
    let during = try #require(try await library.sessions.refresh(.whileIndexing, of: library.whole))

    let end = try #require(try await library.sessions.refresh(.indexingEnded, of: library.whole))
    let fresh = try await library.freshOrder(library.whole, byFolder)
    #expect(end.itemIDs.sorted() == fresh.sorted())
    if count > 100 {
        #expect(end.itemIDs == fresh)
    } else {
        #expect(end.itemIDs.starts(with: first.itemIDs))
        #expect(end.itemIDs.suffix(count).sorted() == added)
        #expect(end.revision == during.revision)
    }

    // A reshuffle mixes everything.
    let reshuffled = try await library.sessions.start(library.whole, configuration: byFolder, seed: .new)
    #expect(reshuffled.itemIDs == (try await library.freshOrder(library.whole, byFolder)))
}

/// Several jobs, or one that is paused again and again.
@Test func photosOfSeveralIndexJobsDontAddUp() async throws {
    let library = try ShuffledLibrary()
    try library.add(20, to: library.trip)
    var shown = try await library.sessions.start(library.whole, configuration: byFolder)
    for job in 0..<8 {
        try library.add(10, to: library.day)
        // The end of a job finds what no refresh found before.
        if job.isMultiple(of: 2) {
            _ = try await library.sessions.refresh(.whileIndexing, of: library.whole)
        }
        let end = try #require(try await library.sessions.refresh(.indexingEnded, of: library.whole))
        #expect(end.itemIDs.count == 30 + job * 10)
        #expect(end.itemIDs.starts(with: shown.itemIDs), "job \(job)")
        shown = end
    }
}

@Test func aRescanAddsAndRemovesPhotosWithoutMovingTheOthers() async throws {
    let library = try ShuffledLibrary()
    let trip = try library.add(20, to: library.trip)
    let other = try library.add(5, to: library.other)
    let first = try await library.sessions.start(library.whole, configuration: byFolder)
    try library.move(trip[0], to: library.other)
    try library.move(trip[1], to: library.day)
    try library.move(other[0], to: library.trip)
    try library.catalog.markMediaItemsMissing(ids: [trip[2]])
    _ = try library.catalog.setMediaItemColorLabels(ids: [trip[3]], label: .red)

    let second = try #require(try await library.sessions.refresh(.afterChanges, of: library.whole))
    #expect(second.itemIDs == first.itemIDs.filter { $0 != trip[0] } + [other[0]])
    #expect(second.revision > first.revision)

    // A photo that comes back is new to this order.
    try library.move(trip[0], to: library.trip)
    let third = try #require(try await library.sessions.refresh(.afterChanges, of: library.whole))
    #expect(third.itemIDs == second.itemIDs + [trip[0]])

    let same = try #require(try await library.sessions.refresh(.afterChanges, of: library.whole))
    #expect(same.revision == third.revision)
}

@Test func photosThatOnlyLeaveDontMoveTheOthersWhenIndexingEnds() async throws {
    let library = try ShuffledLibrary()
    let trip = try library.add(20, to: library.trip)
    try library.add(5, to: library.day)
    let first = try await library.sessions.start(library.whole, configuration: byFolder)
    try library.move(trip[0], to: library.other)
    try library.catalog.markMediaItemsMissing(ids: [trip[1]])

    let end = try #require(try await library.sessions.refresh(.indexingEnded, of: library.whole))

    #expect(end.itemIDs == first.itemIDs.filter { $0 != trip[0] })
    // Opened again, the missing one is at the end.
    #expect(try await library.freshOrder(library.whole, byFolder).last == trip[1])
}

@Test func aRefreshNeverStartsASession() async throws {
    let library = try ShuffledLibrary()
    try library.add(5, to: library.trip)
    for reason in [OrderingRefresh.whileIndexing, .afterChanges, .indexingEnded] {
        #expect(try await library.sessions.refresh(reason, of: library.whole) == nil)
    }

    let shown = try await library.sessions.start(library.own, configuration: .uniform)
    let closed = await library.sessions.close()
    #expect(try await library.sessions.refresh(.afterChanges, of: library.own) == nil)
    // A result from before that arrives late is older than the end of the session,
    // and a new session is newer.
    #expect(closed > shown.revision)
    #expect(try await library.sessions.start(library.own, configuration: .uniform).revision > closed)
}

@Test func aShuffleThatFailsLeavesTheOneShown() async throws {
    let library = try ShuffledLibrary()
    try library.add(5, to: library.trip)
    let first = try await library.sessions.start(library.whole, configuration: .uniform)
    try library.catalog.putFolder(library.trip.id, inside: library.day.id)

    await #expect(throws: CatalogError.folderNotFound(99)) {
        _ = try await library.sessions.start(Population(folderID: 99), configuration: .uniform)
    }
    await #expect(throws: ShuffleError.folderCycle(library.trip.id)) {
        _ = try await library.sessions.start(library.whole, configuration: .hierarchical(), seed: .new)
    }

    #expect(library.savedSeed.rawValue == 500)
    let update = try #require(try await library.sessions.refresh(.afterChanges, of: library.whole))
    #expect(update.itemIDs == first.itemIDs)
    #expect(update.revision == first.revision)
    // The seed of the one that failed isn't used later either.
    #expect(try await library.sessions.start(library.own, configuration: .uniform)
        .session.seed == first.session.seed)
}

@Test func photosFromARescanDontMakeTheNextIndexRunMoveTheOthers() async throws {
    let library = try ShuffledLibrary()
    try library.add(30, to: library.trip)
    try library.add(30, to: library.day)
    let first = try await library.sessions.start(library.whole, configuration: byFolder)
    let found = try library.add(1, to: library.day)
    let rescanned = try #require(
        try await library.sessions.refresh(.afterChanges, of: library.whole))
    #expect(rescanned.itemIDs == first.itemIDs + found)

    // The run finds nothing new.
    let during = try await library.sessions.refresh(.whileIndexing, of: library.whole)
    #expect(during?.revision == rescanned.revision)
    let end = try #require(try await library.sessions.refresh(.indexingEnded, of: library.whole))
    #expect(end.itemIDs == rescanned.itemIDs)
    #expect(end.revision == rescanned.revision)

    // The next one does, and then everything is balanced.
    try library.add(62, to: library.trip)
    let balanced = try #require(
        try await library.sessions.refresh(.indexingEnded, of: library.whole))
    #expect(balanced.itemIDs == (try await library.freshOrder(library.whole, byFolder)))
}

/// Photos of an index job that is still running may be most of the order.
@Test func aRescanNeverMovesPhotos() async throws {
    let library = try ShuffledLibrary()
    try library.add(3, to: library.trip)
    _ = try await library.sessions.start(library.whole, configuration: byFolder)
    try library.add(40, to: library.trip)
    let during = try #require(try await library.sessions.refresh(.whileIndexing, of: library.whole))
    let found = try library.add(1, to: library.day)

    let rescanned = try #require(try await library.sessions.refresh(.afterChanges, of: library.whole))
    #expect(rescanned.itemIDs == during.itemIDs + found)

    // The end of the job still balances all of them.
    let end = try #require(try await library.sessions.refresh(.indexingEnded, of: library.whole))
    #expect(end.itemIDs == (try await library.freshOrder(library.whole, byFolder)))
}

@Test func aRefreshForAnotherViewDoesNothing() async throws {
    let library = try ShuffledLibrary()
    try library.add(5, to: library.trip)
    let shown = try await library.sessions.start(library.whole, configuration: byFolder)
    try library.add(3, to: library.trip)

    for population in [library.own, Population(folderID: library.other.id)] {
        #expect(try await library.sessions.refresh(.indexingEnded, of: population) == nil)
    }

    // The change is still there to be found.
    let update = try #require(try await library.sessions.refresh(.whileIndexing, of: library.whole))
    #expect(update.revision == shown.revision + 1)
    #expect(update.itemIDs.starts(with: shown.itemIDs))
}
