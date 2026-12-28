// Covers how an open shuffle changes in features/browsing/shuffle.feature, and an
// open sorted view in features/browsing/sort-order.feature.
import Testing
@testable import ChidoriDomain

private let population = Population(folderID: 1, includesSubfolders: true)
private let byFolder = ShuffleConfiguration.stratified(by: .folder)
private let seed = ShuffleSeed(rawValue: 5)

/// Items 1...100 in folder 10 and 101...104 in folder 11, of which 90 is missing.
private func makeSession(lastItemID: Int64 = 110) throws -> OrderingSession {
    let items = (1...104).filter { $0 != 90 }.map { id in
        ShuffleItem(id: Int64(id), group: .folder(id > 100 ? 11 : 10))
    }
    return try OrderingSession(
        of: population,
        read: PopulationInput(
            input: ShuffleInput(items, groupedBy: .folder, missingItemIDs: [90]),
            lastItemID: lastItemID),
        configuration: byFolder, seed: seed)
}

@Test func aSessionHasTheOrderOfItsConfigurationAndSeed() throws {
    let session = try makeSession()

    #expect(session.snapshot.population == population)
    #expect(session.snapshot.count == 104)
    #expect(session.snapshot.itemIDs.last == 90)
    // Two folders take turns until the smaller one runs out after four rounds.
    #expect(Set(session.snapshot.itemIDs.prefix(8)).isSuperset(of: [101, 102, 103, 104]))
    #expect(!session.needsBalancing)
    #expect(try makeSession().snapshot == session.snapshot)
}

/// The app has one seed. If orders followed from it alone, the third photo by name would
/// have the same place in every folder with as many photos.
@Test(arguments: [ShuffleConfiguration.uniform, .stratified(by: .captureYear)])
func foldersWithEquallyManyPhotosHaveTheirOwnPatterns(configuration: ShuffleConfiguration) throws {
    var patterns: Set<[Int64]> = []
    var missingPatterns: Set<[Int64]> = []
    for folderID in Int64(1)...200 {
        // 24 photos of two years, and 12 that are missing.
        let first = folderID * 100
        let photos = Array(first..<first + 24)
        let missing = Array(first + 24..<first + 36)
        let input = configuration == .uniform
            ? try ShuffleInput(ungrouped: photos, missingItemIDs: missing)
            : try ShuffleInput(
                photos.map { ShuffleItem(id: $0, group: .captureYear($0 % 2)) },
                groupedBy: .captureYear, missingItemIDs: missing)
        let session = try OrderingSession(
            of: Population(folderID: folderID),
            read: PopulationInput(input: input, lastItemID: 100_000),
            configuration: configuration, seed: seed)
        // The user only knows the seed of the app.
        #expect(session.seed == seed)
        let places = session.snapshot.itemIDs.map { $0 - first }
        patterns.insert(Array(places.prefix(24)))
        missingPatterns.insert(Array(places.suffix(12)))
    }
    #expect(patterns.count == 200)
    #expect(missingPatterns.count == 200)
}

private struct GoldenOrder: Sendable {
    let population: Population
    let order: [Int64]
    let arrivals: [Int64]
}

/// The exact orders of two folders and a smart collection with the same photos and the same seed
/// of the app: 1–14, the missing 20–24, and 30–34 that arrive later. The smart collection has the
/// ID of a folder too. The seed promises them, and they come from a separate model,
/// `scripts/shuffle-model.py`, like the golden orders of the strategies.
private let goldenOrders = [
    GoldenOrder(
        population: Population(folderID: 1),
        order: [8, 5, 11, 1, 14, 3, 10, 9, 6, 13, 12, 7, 2, 4, 23, 20, 21, 24, 22],
        arrivals: [33, 30, 31, 32, 34]),
    GoldenOrder(
        population: Population(folderID: 2),
        order: [10, 1, 2, 7, 3, 4, 12, 14, 11, 13, 6, 8, 5, 9, 24, 20, 22, 21, 23],
        arrivals: [30, 32, 34, 31, 33]),
    GoldenOrder(
        population: .collection(2),
        order: [11, 2, 7, 4, 1, 10, 5, 6, 13, 14, 3, 12, 8, 9, 22, 24, 23, 21, 20],
        arrivals: [31, 32, 33, 34, 30]),
]

@Test(arguments: goldenOrders)
private func theOrderFollowsFromTheSeedAndTheFolderOrSmartCollection(golden: GoldenOrder) throws {
    let (order, arrivals) = (golden.order, golden.arrivals)
    let session = try OrderingSession(
        of: golden.population,
        read: PopulationInput(
            input: ShuffleInput(ungrouped: Array(1...14), missingItemIDs: Array(20...24)),
            lastItemID: 24),
        configuration: .uniform, seed: ShuffleSeed(rawValue: 2_026))
    #expect(session.snapshot.itemIDs == order)

    // Found while photos are being indexed, or by a comparison of everything.
    var indexed = session
    _ = try indexed.append(PopulationItemIDs(itemIDs: Array(30...34), lastItemID: 34))
    #expect(indexed.snapshot.itemIDs == order + arrivals)
    var compared = session
    _ = try compared.match(
        PopulationItemIDs(itemIDs: Array(1...14) + Array(20...24) + Array(30...34), lastItemID: 34),
        afterIndexing: true)
    #expect(compared.snapshot.itemIDs == order + arrivals)
}

@Test func newerItemsFollowWithoutMovingTheOthers() throws {
    var session = try makeSession()
    let before = session.snapshot.itemIDs

    #expect(try session.append(PopulationItemIDs(itemIDs: Array(120...150), lastItemID: 160)))

    #expect(Array(session.snapshot.itemIDs.prefix(104)) == before)
    let tail = session.snapshot.itemIDs.dropFirst(104)
    #expect(tail.sorted() == Array(120...150))
    #expect(Array(tail) != Array(120...150))
    #expect(!session.needsBalancing)
    #expect(session.lastItemID == 160)
}

@Test func aRefreshWithoutNewItemsOnlyRemembersHowFarItRead() throws {
    var session = try makeSession()
    let before = session.snapshot

    #expect(try !session.append(PopulationItemIDs(itemIDs: [], lastItemID: 130)))
    #expect(session.snapshot == before)
    #expect(!session.needsBalancing)
    #expect(session.lastItemID == 130)

    // The newest item of the catalog was deleted. Its ID is never used again.
    #expect(try !session.append(PopulationItemIDs(itemIDs: [], lastItemID: 120)))
    #expect(try !session.match(PopulationItemIDs(itemIDs: Array(1...104), lastItemID: 120), afterIndexing: true))
    #expect(session.snapshot == before)
    #expect(session.lastItemID == 130)
}

@Test func comparingFindsWhatLeftAndWhatCameInWithAnOlderID() throws {
    var session = try makeSession()
    let before = session.snapshot.itemIDs
    // As many came as left, so counting them would show no difference.
    let now: [Int64] = (1...104).filter { ![3, 50].contains($0) } + [105, 200]

    #expect(try session.match(PopulationItemIDs(itemIDs: now.reversed(), lastItemID: 200), afterIndexing: true))

    #expect(Array(session.snapshot.itemIDs.prefix(102)) == before.filter { ![3, 50].contains($0) })
    #expect(session.snapshot.itemIDs.suffix(2).sorted() == [105, 200])
    #expect(!session.needsBalancing)
    #expect(session.lastItemID == 200)
}

@Test func anItemThatComesBackIsNew() throws {
    var session = try makeSession()

    #expect(try session.match(PopulationItemIDs(itemIDs: Array(2...104), lastItemID: 110), afterIndexing: true))
    #expect(!session.needsBalancing)
    #expect(session.snapshot.population == population)

    #expect(try session.match(PopulationItemIDs(itemIDs: Array(1...104), lastItemID: 110), afterIndexing: true))
    #expect(session.snapshot.itemIDs.last == 1)
    #expect(!session.needsBalancing)
}

/// The session begins with 104 items.
@Test(arguments: [(0, false), (1, false), (103, false), (104, false), (105, true), (5_000, true)])
func balancingIsNecessaryOnlyIfMoreThanHalfOfTheOrderIsNew(added: Int64, needsBalancing: Bool) throws {
    let new = Array(111..<111 + added)
    let last = 110 + added
    var appended = try makeSession()
    _ = try appended.append(PopulationItemIDs(itemIDs: new, lastItemID: last))
    #expect(appended.needsBalancing == needsBalancing)

    // In two parts, and both found by a comparison.
    var compared = try makeSession()
    _ = try compared.match(
        PopulationItemIDs(itemIDs: Array(1...104) + new.prefix(60), lastItemID: last), afterIndexing: true)
    _ = try compared.match(
        PopulationItemIDs(itemIDs: Array(1...104) + new, lastItemID: last), afterIndexing: true)
    #expect(compared.needsBalancing == needsBalancing)
}

@Test func anOrderThatWasEmptyIsNew() throws {
    var session = try OrderingSession(
        of: population, read: PopulationInput(input: ShuffleInput(ungrouped: []), lastItemID: 0),
        configuration: .uniform, seed: seed)
    #expect(!session.needsBalancing)
    _ = try session.append(PopulationItemIDs(itemIDs: [1], lastItemID: 1))
    #expect(session.needsBalancing)
}

/// Only what is still there counts.
@Test func itemsThatLeaveChangeHowMuchOfTheOrderIsNew() throws {
    var session = try makeSession()
    _ = try session.append(PopulationItemIDs(itemIDs: Array(201...260), lastItemID: 260))
    #expect(!session.needsBalancing)

    // 59 of the first ones are left, and 60 new ones.
    _ = try session.match(
        PopulationItemIDs(itemIDs: Array(1...59) + Array(201...260), lastItemID: 260), afterIndexing: true)
    #expect(session.needsBalancing)

    // Now 59 new ones too.
    _ = try session.match(
        PopulationItemIDs(itemIDs: Array(1...59) + Array(201...259), lastItemID: 260), afterIndexing: true)
    #expect(!session.needsBalancing)
}

/// The user has seen them in their places by then.
@Test func itemsAreNotNewAnymoreOnceTheOrderIsSettled() throws {
    var session = try makeSession()
    var last: Int64 = 200
    for _ in 0..<10 {
        // Two thirds of what is there.
        let count = Int64(session.snapshot.count * 2 / 3)
        _ = try session.append(PopulationItemIDs(itemIDs: Array(last + 1...last + count), lastItemID: last + count))
        last += count
        #expect(!session.needsBalancing)
        session.settle()
    }
    #expect(session.snapshot.count > 104 * 100)

    let count = Int64(session.snapshot.count)
    _ = try session.append(PopulationItemIDs(itemIDs: Array(last + 1...last + count + 1), lastItemID: last + count + 1))
    #expect(session.needsBalancing)
    session.settle()
    #expect(!session.needsBalancing)
}

@Test func itemsFromARescanDontMakeBalancingNecessary() throws {
    var session = try makeSession()

    #expect(try session.match(
        PopulationItemIDs(itemIDs: Array(1...400), lastItemID: 400), afterIndexing: false))
    #expect(session.snapshot.count == 400)
    #expect(!session.needsBalancing)
    _ = try session.append(PopulationItemIDs(itemIDs: Array(401...800), lastItemID: 800))
    #expect(!session.needsBalancing)

    // It still is if indexing had added most of the others before.
    _ = try session.append(PopulationItemIDs(itemIDs: [801], lastItemID: 801))
    #expect(session.needsBalancing)
    _ = try session.match(PopulationItemIDs(itemIDs: Array(1...802), lastItemID: 802), afterIndexing: false)
    #expect(session.needsBalancing)
}

@Test func workingOutASessionCanBeCanceled() throws {
    let cancel: () throws -> Void = { throw CancellationError() }
    let session = try makeSession()
    let input = PopulationInput(input: try ShuffleInput(ungrouped: [1]), lastItemID: 1)

    #expect(throws: CancellationError.self) {
        _ = try OrderingSession(
            of: population, read: input, configuration: .uniform, seed: seed,
            checkCancellation: cancel)
    }
    #expect(throws: CancellationError.self) {
        var copy = session
        _ = try copy.append(
            PopulationItemIDs(itemIDs: [200, 201], lastItemID: 201), checkCancellation: cancel)
    }
    #expect(throws: CancellationError.self) {
        var copy = session
        _ = try copy.match(
            PopulationItemIDs(itemIDs: [1], lastItemID: 201), afterIndexing: true,
            checkCancellation: cancel)
    }
}

@Test func aSortedSessionTakesOverTheOrderThatWasRead() throws {
    var session = OrderingSession(
        of: population, read: PopulationItemIDs(itemIDs: [3, 1, 2], lastItemID: 7), sortedBy: .captureDate)
    #expect(session.snapshot.population == population)
    #expect(session.snapshot.itemIDs == [3, 1, 2])
    #expect(session.lastItemID == 7)
    #expect(session.order == .sorted(.captureDate))
    #expect(session.seed == nil)

    // The same items in the same order.
    #expect(try !session.match(
        PopulationItemIDs(itemIDs: [3, 1, 2], lastItemID: 9), afterIndexing: true))
    #expect(session.lastItemID == 9)
    // The same items in another order.
    #expect(try session.match(
        PopulationItemIDs(itemIDs: [1, 3, 2], lastItemID: 9), afterIndexing: true))
    #expect(session.snapshot.itemIDs == [1, 3, 2])
    // Others, in the middle too.
    #expect(try session.match(
        PopulationItemIDs(itemIDs: [1, 10, 2], lastItemID: 10), afterIndexing: true))
    #expect(session.snapshot.itemIDs == [1, 10, 2])
    #expect(session.lastItemID == 10)
    // Nothing has to be balanced, however many are new.
    #expect(try session.match(
        PopulationItemIDs(itemIDs: Array(1...50), lastItemID: 50), afterIndexing: true))
    #expect(!session.needsBalancing)
}

/// Otherwise items that a refresh found but didn't sort in would never be found
/// again.
@Test func newItemsStayNewUntilASortedSessionTakesThemIn() throws {
    var session = OrderingSession(
        of: population, read: PopulationItemIDs(itemIDs: [2, 1], lastItemID: 7), sortedBy: .filename)

    #expect(try !session.append(PopulationItemIDs(itemIDs: [8], lastItemID: 9)))
    #expect(session.snapshot.itemIDs == [2, 1])
    #expect(session.lastItemID == 7)

    #expect(try !session.append(PopulationItemIDs(itemIDs: [], lastItemID: 9)))
    #expect(session.lastItemID == 9)
}
