// Covers whole-library move matching storage in
// features/indexing/folder-rescan.feature.
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriPersistence

private func makeMatchDraft(
    root: RootFolder,
    folderID: Int64? = nil,
    path: String,
    dateAdded: Int64 = 5_000,
    fileSize: Int64 = 100,
    captureDate: Int64 = 100,
    fingerprint: ContentFingerprint? = nil,
    replacedFingerprint: ContentFingerprint? = nil,
    isProvisional: Bool = false,
    colorLabel: Label? = nil
) throws -> MediaItemDraft {
    try MediaItemDraft(
        volumeID: root.volumeID,
        folderID: folderID ?? root.id,
        kind: .photo,
        path: try RelativePath(path),
        metadata: .photo(try PhotoMetadata(captureDate: captureDate, width: 10, height: 10)),
        fileSize: fileSize,
        modifiedAt: 1_000,
        dateAdded: dateAdded,
        contentFingerprint: fingerprint,
        isProvisional: isProvisional,
        replacedFingerprint: replacedFingerprint,
        colorLabel: colorLabel
    )
}

private func assertMoveMatchingQueriesContract(
    _ catalog: any CatalogStore & CatalogWriter
) throws {
    let identity = try #require(VolumeIdentity(networkServer: "nas.local", share: "photos"))
    let root = try catalog.addRootFolder(
        AddRootFolderCommand(volumeIdentity: identity, rootPath: try RelativePath("Library"))
    )
    let fpOld = try ContentFingerprint(fileSize: 100, sha256: String(repeating: "a", count: 64))
    let fpNew = try ContentFingerprint(fileSize: 100, sha256: String(repeating: "b", count: 64))
    try catalog.upsertMediaItems([
        try makeMatchDraft(root: root, path: "Library/a.jpg", fingerprint: fpNew,
                           replacedFingerprint: fpOld),
        try makeMatchDraft(root: root, path: "Library/b.jpg", fingerprint: fpOld,
                           isProvisional: true),
        try makeMatchDraft(root: root, path: "Library/c.jpg", fileSize: 200,
                           fingerprint: try ContentFingerprint(fileSize: 200,
                               sha256: String(repeating: "c", count: 64))),
    ])
    let all = try catalog.mediaItems(inFolder: root.id)
    let byPath = Dictionary(uniqueKeysWithValues: all.map { ($0.path.displayPath, $0) })

    #expect(Set(try catalog.mediaItems(fileSize: 100).map(\.id)) == Set([
        try #require(byPath["Library/a.jpg"]).id,
        try #require(byPath["Library/b.jpg"]).id,
    ]))
    #expect(try catalog.provisionalMediaItems().map(\.path.displayPath) == ["Library/b.jpg"])
    #expect(try catalog.mediaItems(withReplacedFingerprint: fpOld).map(\.path.displayPath)
        == ["Library/a.jpg"])
}

@Test func fakeCatalogSatisfiesMoveMatchingQueriesContract() throws {
    try assertMoveMatchingQueriesContract(FakeCatalog())
}

@Test func grdbCatalogSatisfiesMoveMatchingQueriesContract() throws {
    try assertMoveMatchingQueriesContract(try CatalogDatabase(path: ":memory:"))
}

private func assertReplacementSwapContract(
    _ catalog: any CatalogStore & CatalogWriter
) throws {
    let identity = try #require(VolumeIdentity(networkServer: "nas.local", share: "photos"))
    let root = try catalog.addRootFolder(
        AddRootFolderCommand(volumeIdentity: identity, rootPath: try RelativePath("Library"))
    )
    let folder = try catalog.upsertFolder(
        volumeID: root.volumeID,
        parentID: root.id,
        path: try RelativePath("Library/Photos"),
        indexState: .indexed
    )
    let fpOld = try ContentFingerprint(fileSize: 100, sha256: String(repeating: "a", count: 64))
    let fpNew = try ContentFingerprint(fileSize: 150, sha256: String(repeating: "b", count: 64))
    try catalog.upsertMediaItems([
        try makeMatchDraft(root: root, folderID: folder.id, path: "Library/Photos/IMG.jpg",
                           dateAdded: 5_000, fileSize: 150, captureDate: 200, fingerprint: fpNew),
        try makeMatchDraft(root: root, folderID: folder.id,
                           path: "Library/Photos/IMG.jpg_original",
                           dateAdded: 6_000, fileSize: 100, captureDate: 100,
                           fingerprint: fpOld, isProvisional: true),
    ])
    let seeded = try catalog.mediaItems(inFolder: folder.id)
    let old = try #require(seeded.first { $0.path.displayPath == "Library/Photos/IMG.jpg" })
    let provisional = try #require(
        seeded.first { $0.path.displayPath == "Library/Photos/IMG.jpg_original" }
    )
    _ = try catalog.setMediaItemColorLabels(ids: [old.id], label: .red)
    try catalog.upsertMediaItems([
        try makeMatchDraft(root: root, folderID: folder.id, path: "Library/Photos/IMG.jpg",
                           dateAdded: 5_000, fileSize: 150, captureDate: 200, fingerprint: fpNew,
                           replacedFingerprint: fpOld, colorLabel: .red),
    ])

    // The old row must be labeled and remember an earlier fingerprint.
    let unlabeled = try catalog.mediaItems(inFolder: folder.id)
        .first { $0.path.displayPath == "Library/Photos/IMG.jpg_original" }
    #expect(throws: CatalogError.invalidMediaItem) {
        try catalog.swapReplacedMediaItems(
            oldItemID: try #require(unlabeled).id,
            provisionalItemID: old.id
        )
    }
    #expect(try catalog.mediaItems(inFolder: folder.id).count == 2)

    try catalog.swapReplacedMediaItems(oldItemID: old.id, provisionalItemID: provisional.id)
    let after = try catalog.mediaItems(inFolder: folder.id)
    #expect(after.count == 2)
    let movedOld = try #require(after.first { $0.id == old.id })
    #expect(movedOld.path.displayPath == "Library/Photos/IMG.jpg_original")
    #expect(movedOld.colorLabel == .red)
    #expect(movedOld.dateAdded == old.dateAdded)
    #expect(!movedOld.isProvisional)
    #expect(movedOld.fileSize == 100)
    #expect(movedOld.contentFingerprint == fpOld)
    #expect(movedOld.replacedFingerprint == nil)
    let replacement = try #require(after.first { $0.id == provisional.id })
    #expect(replacement.path.displayPath == "Library/Photos/IMG.jpg")
    #expect(replacement.colorLabel == nil)
    #expect(replacement.dateAdded == provisional.dateAdded)
    #expect(replacement.isProvisional)
    #expect(replacement.fileSize == 150)
    #expect(replacement.contentFingerprint == fpNew)
    #expect(replacement.replacedFingerprint == nil)
}

@Test func fakeCatalogSatisfiesReplacementSwapContract() throws {
    try assertReplacementSwapContract(FakeCatalog())
}

@Test func grdbCatalogSatisfiesReplacementSwapContract() throws {
    try assertReplacementSwapContract(try CatalogDatabase(path: ":memory:"))
}

private func assertDisplacedPresentItemKeepsReplacedFingerprintContract(
    _ catalog: any CatalogStore & CatalogWriter
) throws {
    let identity = try #require(VolumeIdentity(networkServer: "nas.local", share: "photos"))
    let root = try catalog.addRootFolder(
        AddRootFolderCommand(volumeIdentity: identity, rootPath: try RelativePath("Library"))
    )
    let fpOld = try ContentFingerprint(fileSize: 100, sha256: String(repeating: "a", count: 64))
    let fpNew = try ContentFingerprint(fileSize: 150, sha256: String(repeating: "b", count: 64))
    try catalog.upsertMediaItems([
        try makeMatchDraft(root: root, path: "Library/IMG.jpg", dateAdded: 100,
                           fileSize: 100, fingerprint: fpOld),
    ])
    let first = try #require(try catalog.mediaItems(inFolder: root.id).first)
    try catalog.markMediaItemsMissing(ids: [first.id])
    try catalog.upsertMediaItems([
        try makeMatchDraft(root: root, path: "Library/IMG.jpg", dateAdded: 500,
                           fileSize: 150, captureDate: 200, fingerprint: fpNew),
    ])
    let present = try #require(
        try catalog.mediaItems(inFolder: root.id).first { !$0.isMissing }
    )
    _ = try catalog.setMediaItemColorLabels(ids: [present.id], label: .red)
    try catalog.upsertMediaItems([
        try makeMatchDraft(root: root, path: "Library/IMG.jpg", dateAdded: 500,
                           fileSize: 150, captureDate: 200, fingerprint: fpNew,
                           replacedFingerprint: fpOld, colorLabel: .red),
    ])

    // The original file is back, so the replacement becomes missing. It must
    // take its remembered earlier fingerprint back as its own.
    try catalog.upsertMediaItems([
        try makeMatchDraft(root: root, path: "Library/IMG.jpg", dateAdded: 100,
                           fileSize: 100, fingerprint: fpOld),
    ])
    let displaced = try #require(
        try catalog.mediaItems(inFolder: root.id).first { $0.id == present.id }
    )
    #expect(displaced.isMissing)
    #expect(displaced.colorLabel == .red)
    #expect(displaced.fileSize == 100)
    #expect(displaced.contentFingerprint == fpOld)
    #expect(displaced.replacedFingerprint == nil)
}

@Test func fakeCatalogSatisfiesDisplacedItemContract() throws {
    try assertDisplacedPresentItemKeepsReplacedFingerprintContract(FakeCatalog())
}

@Test func grdbCatalogSatisfiesDisplacedItemContract() throws {
    try assertDisplacedPresentItemKeepsReplacedFingerprintContract(try CatalogDatabase(path: ":memory:"))
}

private func assertStaleDraftDoesNotRestoreLabelMemoryContract(
    _ catalog: any CatalogStore & CatalogWriter
) throws {
    let identity = try #require(VolumeIdentity(networkServer: "nas.local", share: "photos"))
    let root = try catalog.addRootFolder(
        AddRootFolderCommand(volumeIdentity: identity, rootPath: try RelativePath("Library"))
    )
    let fpOld = try ContentFingerprint(fileSize: 100, sha256: String(repeating: "a", count: 64))
    let fpNew = try ContentFingerprint(fileSize: 150, sha256: String(repeating: "b", count: 64))
    try catalog.upsertMediaItems([
        try makeMatchDraft(root: root, path: "Library/IMG.jpg", dateAdded: 500,
                           fileSize: 150, captureDate: 200, fingerprint: fpNew),
    ])
    let item = try #require(try catalog.mediaItems(inFolder: root.id).first)
    _ = try catalog.setMediaItemColorLabels(ids: [item.id], label: .red)
    try catalog.upsertMediaItems([
        try makeMatchDraft(root: root, path: "Library/IMG.jpg", dateAdded: 500,
                           fileSize: 150, captureDate: 200, fingerprint: fpNew,
                           replacedFingerprint: fpOld, colorLabel: .red),
    ])
    // The user relabels while a scan still holds the red snapshot.
    _ = try catalog.setMediaItemColorLabels(ids: [item.id], label: .blue)
    try catalog.upsertMediaItems([
        try makeMatchDraft(root: root, path: "Library/IMG.jpg", dateAdded: 500,
                           fileSize: 150, captureDate: 200, fingerprint: fpNew,
                           replacedFingerprint: fpOld, colorLabel: .red),
    ])

    let after = try #require(try catalog.mediaItems(inFolder: root.id).first { $0.id == item.id })
    #expect(after.colorLabel == .blue)
    #expect(after.replacedFingerprint == nil)
}

@Test func fakeCatalogDoesNotRestoreLabelMemoryFromStaleDraft() throws {
    try assertStaleDraftDoesNotRestoreLabelMemoryContract(FakeCatalog())
}

@Test func grdbCatalogDoesNotRestoreLabelMemoryFromStaleDraft() throws {
    try assertStaleDraftDoesNotRestoreLabelMemoryContract(try CatalogDatabase(path: ":memory:"))
}
