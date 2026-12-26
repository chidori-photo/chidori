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
            metadata: .photo(try PhotoMetadata(captureDate: 100)),
            fileSize: 100,
            modifiedAt: 800,
            dateAdded: 10
        ),
        try MediaItemDraft(
            volumeID: root.volumeID,
            folderID: root.id,
            kind: .photo,
            path: try RelativePath("Library/A.jpg"),
            metadata: .photo(try PhotoMetadata(captureDate: nil)),
            fileSize: 100,
            modifiedAt: 300,
            dateAdded: 30
        ),
        try MediaItemDraft(
            volumeID: root.volumeID,
            folderID: root.id,
            kind: .photo,
            path: try RelativePath("Library/b.jpg"),
            metadata: .photo(try PhotoMetadata(captureDate: 300)),
            fileSize: 100,
            modifiedAt: 600,
            dateAdded: 20
        ),
        try MediaItemDraft(
            volumeID: root.volumeID,
            folderID: root.id,
            kind: .photo,
            path: try RelativePath("Library/c.jpg"),
            metadata: .photo(try PhotoMetadata(captureDate: 300)),
            fileSize: 100,
            modifiedAt: 600,
            dateAdded: 20
        ),
        try MediaItemDraft(
            volumeID: root.volumeID,
            folderID: root.id,
            kind: .video,
            path: try RelativePath("Library/d.mov"),
            metadata: .video(try VideoMetadata(captureDate: 200, durationMilliseconds: 1_000, codec: "hvc1")),
            fileSize: 100,
            modifiedAt: 700,
            dateAdded: 25
        ),
        try MediaItemDraft(
            volumeID: root.volumeID,
            folderID: root.id,
            kind: .unsupported,
            path: try RelativePath("Library/e.raw"),
            metadata: .unsupported,
            fileSize: 100,
            modifiedAt: 900,
            dateAdded: 15
        ),
        try MediaItemDraft(
            volumeID: root.volumeID,
            folderID: child.id,
            kind: .photo,
            path: try RelativePath("Library/Other/child.jpg"),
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
    #expect(ids.count == 6)
    let zID = ids[0]
    let aID = ids[1]
    let bID = ids[2]
    let cID = ids[3]
    let dID = ids[4]
    let eID = ids[5]

    // Filename: canonical key then ID.
    #expect(try catalog.mediaItemIDs(inFolder: fixture.rootID, sortedBy: .filename)
        == [aID, bID, cID, dID, eID, zID])
    // Capture date: newest first, nil last, ties by canonical filename.
    #expect(try catalog.mediaItemIDs(inFolder: fixture.rootID, sortedBy: .captureDate)
        == [bID, cID, dID, zID, aID, eID])
    // Date modified: newest file first for photos, videos and other files, ties by filename.
    #expect(try catalog.mediaItemIDs(inFolder: fixture.rootID, sortedBy: .dateModified)
        == [eID, zID, dID, bID, cID, aID])
    // Date added: newest first, ties by canonical filename.
    #expect(try catalog.mediaItemIDs(inFolder: fixture.rootID, sortedBy: .dateAdded)
        == [aID, dID, bID, cID, eID, zID])
    #expect(try catalog.mediaItemIDs(inFolder: fixture.childID, sortedBy: .dateModified)
        == [fixture.childItemID])

    for (order, expected) in [
        (StoredSortOrder.filename, [aID, bID, cID, dID, eID, zID]),
        (.captureDate, [bID, cID, dID, zID, aID, eID]),
        (.dateModified, [eID, zID, dID, bID, cID, aID]),
        (.dateAdded, [aID, dID, bID, cID, eID, zID]),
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
}

@Test func fakeCatalogSatisfiesFolderSortContract() throws {
    try assertSortContract(FakeCatalog())
}

@Test func grdbCatalogSatisfiesFolderSortContract() throws {
    try assertSortContract(try CatalogDatabase(path: ":memory:"))
}
