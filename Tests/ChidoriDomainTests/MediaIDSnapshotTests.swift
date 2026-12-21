import Testing
import ChidoriDomain

@Test func IDSnapshotHoldsPositiveUniqueIDsInOrder() throws {
    let snapshot = try MediaIDSnapshot(folderID: 7, itemIDs: [9, 3, 5])
    #expect(snapshot.folderID == 7)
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
