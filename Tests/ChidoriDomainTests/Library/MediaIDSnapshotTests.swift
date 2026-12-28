import Testing
import ChidoriDomain

@Test func IDSnapshotHoldsPositiveUniqueIDsInOrder() throws {
    let snapshot = try MediaIDSnapshot(folderID: 7, itemIDs: [9, 3, 5])
    #expect(snapshot.population.source == .folder(7))
    #expect(snapshot.itemIDs == [9, 3, 5])
    #expect(snapshot.count == 3)
    #expect(!snapshot.isEmpty)
    #expect(snapshot[0] == 9)
    #expect(snapshot[2] == 5)

    let empty = try MediaIDSnapshot(folderID: 1, itemIDs: [])
    #expect(empty.isEmpty)
    #expect(empty.count == 0)
}

@Test func IDSnapshotRejectsNonPositiveAndDuplicateIdentifiers() {
    #expect(throws: CatalogError.invalidIDSnapshot) {
        _ = try MediaIDSnapshot(folderID: 0, itemIDs: [1])
    }
    #expect(throws: CatalogError.invalidIDSnapshot) {
        _ = try MediaIDSnapshot(folderID: -4, itemIDs: [1])
    }
    #expect(throws: CatalogError.invalidIDSnapshot) {
        _ = try MediaIDSnapshot(folderID: 1, itemIDs: [0])
    }
    #expect(throws: CatalogError.invalidIDSnapshot) {
        _ = try MediaIDSnapshot(folderID: 1, itemIDs: [-2])
    }
    #expect(throws: CatalogError.invalidIDSnapshot) {
        _ = try MediaIDSnapshot(folderID: 1, itemIDs: [4, 2, 4])
    }
}

@Test func IDSnapshotOfAFolderWithItsSubfoldersSaysSo() throws {
    let own = try MediaIDSnapshot(folderID: 7, itemIDs: [9])
    let whole = try MediaIDSnapshot(
        population: Population(folderID: 7, includesSubfolders: true), itemIDs: [9])

    #expect(own.population == Population(folderID: 7, includesSubfolders: false))
    #expect(whole.population.source == .folder(7))
    #expect(whole != own)
}

@Test func newerItemsFollowAtTheEndOfAnIDSnapshot() throws {
    let population = Population(folderID: 7, includesSubfolders: true)
    let snapshot = try MediaIDSnapshot(population: population, itemIDs: [9, 3, 5])

    let longer = try snapshot.appending([12, 10])
    #expect(longer.itemIDs == [9, 3, 5, 12, 10])
    #expect(longer.population == population)
    #expect(try MediaIDSnapshot(folderID: 1, itemIDs: []).appending([2, 1]).itemIDs == [2, 1])

    // 4 isn't in the snapshot, but it isn't newer either.
    for ids in [[9], [12, 4], [12, 12]] as [[Int64]] {
        #expect(throws: CatalogError.invalidIDSnapshot) { _ = try snapshot.appending(ids) }
    }
    #expect(throws: CatalogError.invalidIDSnapshot) {
        _ = try MediaIDSnapshot(folderID: 1, itemIDs: []).appending([0])
    }
}

/// Scenarios: features/browsing/filter-bar.feature
@Test(arguments: [(4, 4), (9, 3), (3, 3), (7, 8), (8, 8), (6, 8), (5, nil)] as [(Int64, Int64?)])
func theItemThatTakesThePlaceOfAHiddenOne(item: Int64, expected: Int64?) throws {
    let all = try MediaIDSnapshot(folderID: 1, itemIDs: [4, 9, 3, 7, 8, 6])
    #expect(all.nearest(to: item, in: all.keeping([3, 4, 8])) == expected)
    #expect(all.nearest(to: item, in: all.keeping([])) == nil)
}

/// Scenarios: features/browsing/filtered-photos-stay.feature
@Test func aRefreshKeepsWhatIsInViewAndBringsOnlyNewItemsThatFit() throws {
    func snapshot(_ ids: [Int64]) throws -> MediaIDSnapshot { try MediaIDSnapshot(folderID: 1, itemIDs: ids) }
    let known = try snapshot([1, 2, 3, 4, 5])
    let shown = try snapshot([1, 3, 5])
    // 1 no longer fits, and the hidden 2 does.
    #expect(try known.keepingInView(shown, of: known, addingNew: snapshot([2, 3, 5])) == shown)
    // 5 is gone, 8 and 9 are new, and only 9 fits.
    let all = try snapshot([9, 1, 2, 8, 3, 4])
    #expect(try all.keepingInView(shown, of: known, addingNew: snapshot([9, 2, 3])).itemIDs == [9, 1, 3])
    // The order can be another one.
    #expect(try snapshot([5, 4, 3, 2, 1]).keepingInView(shown, of: known, addingNew: snapshot([2])).itemIDs == [5, 3, 1])
    // 4 stands for the photo of 3 now, and 8 for the hidden one of 2.
    #expect(try snapshot([1, 4, 5, 8]).keepingInView(
        shown, of: known, addingNew: snapshot([]), replacements: [3: 4, 2: 8]).itemIDs == [1, 4, 5])
}
