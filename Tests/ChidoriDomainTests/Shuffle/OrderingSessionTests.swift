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

@Test func newerItemsFollowWithoutMovingTheOthers() throws {
    var session = try makeSession()
    let before = session.snapshot.itemIDs

    #expect(try session.append(PopulationItemIDs(itemIDs: Array(120...150), lastItemID: 160)))

    #expect(Array(session.snapshot.itemIDs.prefix(104)) == before)
    let tail = session.snapshot.itemIDs.dropFirst(104)
    #expect(tail.sorted() == Array(120...150))
    #expect(Array(tail) != Array(120...150))
    #expect(session.needsBalancing)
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
    #expect(session.needsBalancing)
    #expect(session.lastItemID == 200)
}

@Test func itemsThatOnlyLeaveKeepTheOrderBalanced() throws {
    var session = try makeSession()

    #expect(try session.match(PopulationItemIDs(itemIDs: Array(2...104), lastItemID: 110), afterIndexing: true))
    #expect(!session.needsBalancing)
    #expect(session.snapshot.population == population)

    // One that comes back is new to this order.
    #expect(try session.match(PopulationItemIDs(itemIDs: Array(1...104), lastItemID: 110), afterIndexing: true))
    #expect(session.snapshot.itemIDs.last == 1)
    #expect(session.needsBalancing)

    // It stays unbalanced when others leave.
    #expect(try session.match(PopulationItemIDs(itemIDs: Array(1...103), lastItemID: 110), afterIndexing: true))
    #expect(session.needsBalancing)
}

@Test func itemsFromARescanDontMakeBalancingNecessary() throws {
    var session = try makeSession()

    #expect(try session.match(
        PopulationItemIDs(itemIDs: Array(1...105), lastItemID: 110), afterIndexing: false))
    #expect(session.snapshot.itemIDs.last == 105)
    #expect(!session.needsBalancing)

    // It still is if indexing had added others before.
    _ = try session.append(PopulationItemIDs(itemIDs: [120], lastItemID: 120))
    _ = try session.match(
        PopulationItemIDs(itemIDs: Array(1...106) + [120], lastItemID: 120), afterIndexing: false)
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

/// These numbers are fixed: another rule would change the order of every folder
/// that was never reshuffled.
@Test func aFolderHasASeedFromItsID() {
    #expect(ShuffleSeed(derivedFromFolder: 1).rawValue == 0x910A_2DEC_8902_5CC1)
    #expect(ShuffleSeed(derivedFromFolder: 2).rawValue == 0x9758_35DE_1C97_56CE)
}
