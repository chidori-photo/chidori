import GRDB
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriPersistence

private func makeDraft(
    volumeID: Int64,
    folderID: Int64,
    name: String
) throws -> MediaItemDraft {
    try MediaItemDraft(
        volumeID: volumeID,
        folderID: folderID,
        kind: .photo,
        path: try RelativePath("Library/\(name)"),
        metadata: .photo(try PhotoMetadata(width: 10, height: 20)),
        fileSize: 100,
        modifiedAt: 1_000,
        dateAdded: 2_000
    )
}

private func assertColorLabelContract(_ catalog: any CatalogStore & CatalogWriter) throws {
    let identity = try #require(VolumeIdentity(networkServer: "nas.local", share: "photos"))
    let root = try catalog.addRootFolder(
        AddRootFolderCommand(volumeIdentity: identity, rootPath: try RelativePath("Library"))
    )
    let child = try catalog.upsertFolder(
        volumeID: root.volumeID,
        parentID: root.id,
        path: try RelativePath("Library/Sub"),
        indexState: .indexed
    )
    #expect(child.colorLabel == nil)
    let labeledChild = try catalog.setFolderColorLabel(folderID: child.id, label: .green)
    #expect(labeledChild.colorLabel == .green)
    #expect(try catalog.folder(id: child.id)?.colorLabel == .green)
    #expect(try catalog.childFolders(parentID: root.id).first?.colorLabel == .green)

    // Upserting an existing folder keeps its label.
    let again = try catalog.upsertFolder(
        volumeID: root.volumeID,
        parentID: root.id,
        path: try RelativePath("Library/Sub"),
        indexState: .notIndexed
    )
    #expect(again.colorLabel == .green)
    #expect(again.indexState == .indexed)

    let clearedChild = try catalog.setFolderColorLabel(folderID: child.id, label: nil)
    #expect(clearedChild.colorLabel == nil)
    #expect(throws: CatalogError.folderNotFound(99_999)) {
        _ = try catalog.setFolderColorLabel(folderID: 99_999, label: .red)
    }

    try catalog.upsertMediaItems([
        try makeDraft(volumeID: root.volumeID, folderID: root.id, name: "a.jpg"),
        try makeDraft(volumeID: root.volumeID, folderID: root.id, name: "b.jpg"),
    ])
    let items = try catalog.mediaItems(inFolder: root.id)
        .sorted { $0.path.displayPath < $1.path.displayPath }
    #expect(items.count == 2)
    let first = items[0]
    let second = items[1]
    #expect(first.colorLabel == nil)

    let labeledFirst = try catalog.setMediaItemColorLabel(itemID: first.id, label: .purple)
    #expect(labeledFirst.colorLabel == .purple)
    #expect(try catalog.mediaItems(ids: [first.id]).first?.colorLabel == .purple)

    let batch = try catalog.setMediaItemColorLabels(ids: [first.id, second.id], label: .yellow)
    #expect(batch.count == 2)
    #expect(batch.allSatisfy { $0.colorLabel == .yellow })

    let clearedBatch = try catalog.setMediaItemColorLabels(ids: [first.id], label: nil)
    #expect(clearedBatch.count == 1)
    #expect(clearedBatch[0].colorLabel == nil)
    #expect(try catalog.mediaItems(ids: [second.id]).first?.colorLabel == .yellow)
    #expect(try catalog.setMediaItemColorLabels(ids: [], label: .red).isEmpty)
    // Which labels several items have, without reading the items.
    #expect(try catalog.colorLabels(ofItems: [first.id, second.id]) == [nil, .yellow])
    #expect(try catalog.colorLabels(ofItems: [first.id]) == [nil])
    #expect(try catalog.colorLabels(ofItems: [second.id, 99_999]) == [.yellow])
    #expect(try catalog.colorLabels(ofItems: []).isEmpty)

    // A batch with an unknown item rolls back every label change.
    #expect(throws: CatalogError.mediaItemNotFound(99_999)) {
        _ = try catalog.setMediaItemColorLabels(
            ids: [first.id, 99_999],
            label: .red
        )
    }
    #expect(try catalog.mediaItems(ids: [first.id]).first?.colorLabel == nil)
    #expect(try catalog.mediaItems(ids: [second.id]).first?.colorLabel == .yellow)

    // Upserting an existing item keeps its label.
    _ = try catalog.setMediaItemColorLabel(itemID: first.id, label: .blue)
    try catalog.upsertMediaItems([
        try makeDraft(volumeID: root.volumeID, folderID: root.id, name: "a.jpg")
    ])
    #expect(try catalog.mediaItems(ids: [first.id]).first?.colorLabel == .blue)
    #expect(throws: CatalogError.mediaItemNotFound(88_888)) {
        _ = try catalog.setMediaItemColorLabel(itemID: 88_888, label: .red)
    }

    // Adopting a renamed missing item keeps the same identity and color label.
    try catalog.markMediaItemsMissing(ids: [first.id])
    let missing = try #require(try catalog.mediaItems(ids: [first.id]).first)
    #expect(missing.isMissing)
    let adopted = try MediaItem(
        id: missing.id,
        volumeID: missing.volumeID,
        folderID: missing.folderID,
        kind: missing.kind,
        path: try RelativePath("Library/a-renamed.jpg"),
        metadata: missing.metadata,
        fileSize: missing.fileSize,
        modifiedAt: missing.modifiedAt,
        dateAdded: missing.dateAdded,
        contentFingerprint: missing.contentFingerprint
    )
    let adoptedResult = try catalog.adoptMissingMediaItem(adopted)
    #expect(adoptedResult.colorLabel == .blue)
    #expect(try catalog.mediaItems(ids: [first.id]).first?.colorLabel == .blue)
    #expect(try catalog.mediaItems(ids: [first.id]).first?.displayName == "a-renamed.jpg")
}

@Test func fakeCatalogSatisfiesColorLabelContract() throws {
    try assertColorLabelContract(FakeCatalog())
}

@Test func grdbCatalogSatisfiesColorLabelContract() throws {
    try assertColorLabelContract(try CatalogDatabase(path: ":memory:"))
}
