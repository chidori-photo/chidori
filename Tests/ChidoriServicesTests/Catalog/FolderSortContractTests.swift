// Covers features/browsing/sort-order.feature.
import GRDB
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriPersistence

private struct SortFixture {
    let rootID: Int64
    let childID: Int64
    let rootItemIDs: [Int64]
    let childItemID: Int64
}

private func makeSortFixture(
    _ catalog: any CatalogStore & CatalogWriter
) throws -> SortFixture {
    let identity = try #require(VolumeIdentity(networkServer: "nas.local", share: "photos"))
    let root = try catalog.addRootFolder(
        AddRootFolderCommand(volumeIdentity: identity, rootPath: try RelativePath("Library"))
    )
    let child = try catalog.upsertFolder(
        volumeID: root.volumeID,
        parentID: root.id,
        path: try RelativePath("Library/Other"),
        indexState: .indexed
    )
    let drafts: [MediaItemDraft] = [
        try MediaItemDraft(
            volumeID: root.volumeID,
            folderID: root.id,
            kind: .photo,
            path: try RelativePath("Library/z.jpg"),
            randomKey: try #require(RandomKey(10)),
            metadata: .photo(try PhotoMetadata(captureDate: 100)),
            fileSize: 100,
            modifiedAt: 1_000,
            dateAdded: 10
        ),
        try MediaItemDraft(
            volumeID: root.volumeID,
            folderID: root.id,
            kind: .photo,
            path: try RelativePath("Library/A.jpg"),
            randomKey: try #require(RandomKey(10)),
            metadata: .photo(try PhotoMetadata(captureDate: nil)),
            fileSize: 100,
            modifiedAt: 1_000,
            dateAdded: 30
        ),
        try MediaItemDraft(
            volumeID: root.volumeID,
            folderID: root.id,
            kind: .photo,
            path: try RelativePath("Library/b.jpg"),
            randomKey: try #require(RandomKey(20)),
            metadata: .photo(try PhotoMetadata(captureDate: 300)),
            fileSize: 100,
            modifiedAt: 1_000,
            dateAdded: 20
        ),
        try MediaItemDraft(
            volumeID: root.volumeID,
            folderID: root.id,
            kind: .photo,
            path: try RelativePath("Library/c.jpg"),
            randomKey: try #require(RandomKey(30)),
            metadata: .photo(try PhotoMetadata(captureDate: 300)),
            fileSize: 100,
            modifiedAt: 1_000,
            dateAdded: 20
        ),
        try MediaItemDraft(
            volumeID: root.volumeID,
            folderID: child.id,
            kind: .photo,
            path: try RelativePath("Library/Other/child.jpg"),
            randomKey: try #require(RandomKey(7)),
            metadata: .photo(try PhotoMetadata(captureDate: 1)),
            fileSize: 100,
            modifiedAt: 1_000,
            dateAdded: 1
        ),
    ]
    try catalog.upsertMediaItems(drafts)
    let rootItems = try catalog.mediaItems(inFolder: root.id).sorted { $0.id < $1.id }
    let childItems = try catalog.mediaItems(inFolder: child.id)
    return SortFixture(
        rootID: root.id,
        childID: child.id,
        rootItemIDs: rootItems.map(\.id),
        childItemID: try #require(childItems.first?.id)
    )
}

private func assertSortContract(_ catalog: any CatalogStore & CatalogWriter) throws {
    let fixture = try makeSortFixture(catalog)
    let ids = fixture.rootItemIDs
    #expect(ids.count == 4)
    let zID = ids[0]
    let aID = ids[1]
    let bID = ids[2]
    let cID = ids[3]

    // Filename: canonical key then ID.
    #expect(try catalog.mediaItemIDs(inFolder: fixture.rootID, sortedBy: .filename) == [aID, bID, cID, zID])
    // Capture date: newest first, nil last, ties by canonical filename.
    #expect(try catalog.mediaItemIDs(inFolder: fixture.rootID, sortedBy: .captureDate) == [bID, cID, zID, aID])
    // Date added: newest first, ties by canonical filename.
    #expect(try catalog.mediaItemIDs(inFolder: fixture.rootID, sortedBy: .dateAdded) == [aID, bID, cID, zID])
    // Random: random key then ID.
    #expect(try catalog.mediaItemIDs(inFolder: fixture.rootID, sortedBy: .random) == [zID, aID, bID, cID])
    #expect(try catalog.mediaItemIDs(inFolder: fixture.childID, sortedBy: .random) == [fixture.childItemID])

    for (order, expected) in [
        (FolderSortOrder.filename, [aID, bID, cID, zID]),
        (.captureDate, [bID, cID, zID, aID]),
        (.dateAdded, [aID, bID, cID, zID]),
        (.random, [zID, aID, bID, cID]),
    ] {
        let snapshot = try GetFolderIDSnapshot(store: catalog)
            .execute(folderID: fixture.rootID, sortOrder: order)
        #expect(snapshot.snapshot.itemIDs == expected)

        let page = try GetFolderContentsPage(store: catalog, pageSize: 2)
            .execute(folderID: fixture.rootID, sortOrder: order)
        #expect(page.snapshot.itemIDs == expected)
        #expect(page.items.map(\.id) == Array(expected.prefix(2)))

        let contents = try GetFolderContents(store: catalog)
            .execute(folderID: fixture.rootID, sortOrder: order)
        #expect(contents.items.map(\.id) == expected)
    }

    // Replacement random keys are applied atomically and preserve other folders.
    let childBefore = try #require(try catalog.mediaItems(ids: [fixture.childItemID]).first)
    let assignments = [
        RandomKeyAssignment(itemID: zID, randomKey: try #require(RandomKey(100))),
        RandomKeyAssignment(itemID: aID, randomKey: try #require(RandomKey(50))),
        RandomKeyAssignment(itemID: bID, randomKey: try #require(RandomKey(25))),
        RandomKeyAssignment(itemID: cID, randomKey: try #require(RandomKey(75))),
    ]
    try catalog.applyRandomKeys(folderID: fixture.rootID, assignments: assignments)
    #expect(try catalog.mediaItemIDs(inFolder: fixture.rootID, sortedBy: .random) == [bID, aID, cID, zID])
    #expect(try catalog.mediaItems(ids: [fixture.childItemID]).first?.randomKey == childBefore.randomKey)

    // Invalid assignments reject and leave every key unchanged.
    let beforeInvalid = try catalog.mediaItems(ids: ids).map(\.randomKey)
    #expect(throws: CatalogError.invalidRandomKeyAssignment) {
        try catalog.applyRandomKeys(
            folderID: fixture.rootID,
            assignments: [
                RandomKeyAssignment(itemID: zID, randomKey: try #require(RandomKey(1))),
                RandomKeyAssignment(itemID: aID, randomKey: try #require(RandomKey(2))),
                RandomKeyAssignment(itemID: bID, randomKey: try #require(RandomKey(3))),
            ]
        )
    }
    #expect(try catalog.mediaItems(ids: ids).map(\.randomKey) == beforeInvalid)

    #expect(throws: CatalogError.invalidRandomKeyAssignment) {
        try catalog.applyRandomKeys(
            folderID: fixture.rootID,
            assignments: [
                RandomKeyAssignment(itemID: zID, randomKey: try #require(RandomKey(1))),
                RandomKeyAssignment(itemID: zID, randomKey: try #require(RandomKey(2))),
                RandomKeyAssignment(itemID: bID, randomKey: try #require(RandomKey(3))),
                RandomKeyAssignment(itemID: cID, randomKey: try #require(RandomKey(4))),
            ]
        )
    }
    #expect(throws: CatalogError.invalidRandomKeyAssignment) {
        try catalog.applyRandomKeys(
            folderID: fixture.rootID,
            assignments: [
                RandomKeyAssignment(itemID: zID, randomKey: try #require(RandomKey(1))),
                RandomKeyAssignment(itemID: aID, randomKey: try #require(RandomKey(2))),
                RandomKeyAssignment(itemID: bID, randomKey: try #require(RandomKey(3))),
                RandomKeyAssignment(itemID: fixture.childItemID, randomKey: try #require(RandomKey(4))),
            ]
        )
    }
    #expect(throws: CatalogError.folderNotFound(99_999)) {
        try catalog.applyRandomKeys(folderID: 99_999, assignments: [])
    }

    // Reshuffle deterministic by seed, bounded to one folder and preserves identity.
    let beforeKeys = Dictionary(uniqueKeysWithValues: try catalog.mediaItems(ids: ids).map { ($0.id, $0.randomKey) })
    let reshuffle = ReshuffleFolderOrder(store: catalog, writer: catalog)
    let order = try reshuffle.execute(folderID: fixture.rootID, seed: 42)
    var generator = SplitMix64(seed: 42)
    let filenameOrder = [aID, bID, cID, zID]
    var expected: [Int64: RandomKey] = [:]
    for id in filenameOrder {
        expected[id] = generator.nextRandomKey()
    }
    let expectedOrder = expected.sorted { lhs, rhs in
        if lhs.value != rhs.value { return lhs.value < rhs.value }
        return lhs.key < rhs.key
    }.map(\.key)
    let afterItems = try catalog.mediaItems(ids: ids).sorted { $0.id < $1.id }
    #expect(afterItems.map(\.randomKey) == afterItems.map { expected[$0.id] })
    #expect(afterItems.contains { $0.randomKey != beforeKeys[$0.id] })
    #expect(order == expectedOrder)
    #expect(try catalog.mediaItemIDs(inFolder: fixture.rootID, sortedBy: .random) == expectedOrder)
    #expect(try catalog.mediaItems(ids: [fixture.childItemID]).first?.randomKey == childBefore.randomKey)
    #expect(throws: CatalogError.folderNotFound(88_888)) {
        _ = try ReshuffleFolderOrder(store: catalog, writer: catalog)
            .execute(folderID: 88_888, seed: 1)
    }
    let empty = try catalog.upsertFolder(
        volumeID: 1,
        parentID: fixture.rootID,
        path: try RelativePath("Library/Empty"),
        indexState: .indexed
    )
    #expect(try ReshuffleFolderOrder(store: catalog, writer: catalog)
        .execute(folderID: empty.id, seed: 1).isEmpty)
}

@Test func reshuffleIncludesAnItemThatARescanAddsMeanwhile() throws {
    let catalog = try makeCatalog()
    let root = catalog.root
    let addItem: @Sendable (String) throws -> Void = { [database = catalog.database] name in
        try database.upsertMediaItems([
            MediaItemDraft(
                volumeID: root.volumeID,
                folderID: root.id,
                kind: .unsupported,
                path: RelativePath(root.path.displayPath + "/" + name),
                randomKey: #require(RandomKey(5)),
                metadata: .unsupported,
                fileSize: 1,
                modifiedAt: 1,
                dateAdded: 1
            ),
        ])
    }
    try addItem("a.txt")
    let store = CountingStore(base: catalog.database)
    store.setAfterReadingItems { try addItem("b.txt") }

    let order = try ReshuffleFolderOrder(store: store, writer: catalog.database)
        .execute(folderID: root.id, seed: 42)

    let items = try catalog.database.mediaItems(inFolder: root.id)
    #expect(Set(order) == Set(items.map(\.id)))
    #expect(items.count == 2)
    #expect(items.allSatisfy { $0.randomKey != RandomKey(5) })
}

@Test func fakeCatalogSatisfiesFolderSortContract() throws {
    try assertSortContract(FakeCatalog())
}

@Test func grdbCatalogSatisfiesFolderSortContract() throws {
    try assertSortContract(try CatalogDatabase(path: ":memory:"))
}
