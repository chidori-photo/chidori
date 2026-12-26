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
