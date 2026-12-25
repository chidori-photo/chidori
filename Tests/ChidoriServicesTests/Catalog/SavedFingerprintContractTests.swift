// Covers fingerprints of labeled photos in
// features/labeling/labels-and-moves.feature.
import Testing
import ChidoriDomain
@testable import ChidoriServices
@testable import ChidoriPersistence

private struct Shelf {
    let catalog: any CatalogStore & CatalogWriter
    let root: RootFolder
    let folders: [Folder]

    init(_ catalog: any CatalogStore & CatalogWriter) throws {
        self.catalog = catalog
        let identity = try #require(VolumeIdentity(networkServer: "nas.local", share: "photos"))
        root = try catalog.addRootFolder(
            AddRootFolderCommand(volumeIdentity: identity, rootPath: try RelativePath("Library"))
        )
        let root = root
        folders = try ["A", "B"].map {
            try catalog.upsertFolder(
                volumeID: root.volumeID, parentID: root.id,
                path: try RelativePath("Library/" + $0), indexState: .indexing
            )
        }
    }

    func save(_ path: String, size: Int64 = 100, modifiedAt: Int64 = 1_000) throws {
        let folder = try #require(folders.first { path.hasPrefix($0.path.displayPath + "/") })
        try catalog.upsertMediaItems([MediaItemDraft(
            volumeID: root.volumeID, folderID: folder.id, kind: .photo, path: try RelativePath(path),
            metadata: .photo(try PhotoMetadata(width: 10, height: 10)),
            fileSize: size, modifiedAt: modifiedAt, dateAdded: 1_000, isProvisional: true
        )])
    }

    func item(_ path: String) throws -> MediaItem {
        try #require(try folders.flatMap { try catalog.mediaItems(inFolder: $0.id) }
            .first { $0.path.displayPath == path })
    }

    func now(_ item: MediaItem) throws -> MediaItem {
        try #require(try catalog.mediaItems(ids: [item.id]).first)
    }
}

private func assertSavedFingerprintContract(_ catalog: any CatalogStore & CatalogWriter) throws {
    let shelf = try Shelf(catalog)
    let path = "Library/A/a.jpg"
    try shelf.save(path)
    let seen = try shelf.item(path)

    // Each of these is another file than the one that was read.
    let others = try [
        seen.with(folderID: shelf.folders[1].id, path: "Library/B/a.jpg"),
        seen.with(path: "Library/A/b.jpg"),
        seen.with(fileSize: 101),
        seen.with(modifiedAt: 2_000),
        seen.with(id: 99_999),
    ]
    for other in others {
        #expect(try !catalog.saveFingerprint(fingerprint("b", size: other.fileSize), of: other))
        #expect(try shelf.now(seen).contentFingerprint == nil)
    }

    #expect(try catalog.saveFingerprint(fingerprint("a"), of: seen))
    let saved = try shelf.now(seen)
    #expect(saved.contentFingerprint == (try fingerprint("a")))
    #expect(saved.isProvisional, "It wasn't compared with the others.")
    #expect(try !catalog.saveFingerprint(fingerprint("b"), of: seen), "It has one.")
    #expect(try shelf.now(seen) == saved)

    // It was moved away while it was read, and is still the same photo.
    try shelf.save("Library/A/gone.jpg")
    let gone = try shelf.item("Library/A/gone.jpg")
    try catalog.markMediaItemsMissing(ids: [gone.id])
    #expect(try catalog.saveFingerprint(fingerprint("c"), of: gone))
    #expect(try shelf.now(gone).contentFingerprint == (try fingerprint("c")))
    #expect(try shelf.now(gone).isMissing)
}

private func assertLabeledItemsContract(_ catalog: any CatalogStore & CatalogWriter) throws {
    let shelf = try Shelf(catalog)
    let paths = ["A/labeled", "A/plain", "A/hashed", "A/missing", "B/labeled", "A/keyword", "A/both", "A/hashed keyword"].map { "Library/\($0).jpg" }
    for path in paths { try shelf.save(path) }
    let items = try paths.map { try shelf.item($0) }
    _ = try catalog.setMediaItemColorLabels([items[0], items[2], items[3], items[4]], label: .red)
    _ = try catalog.saveFingerprint(fingerprint("a"), of: items[2])
    try catalog.markMediaItemsMissing(ids: [items[3].id])
    let rome = KeywordChoice.new(KeywordPath(try KeywordName("Rome")), inside: nil)
    _ = try catalog.addKeywords([rome], to: Array(items[5...7]) + [shelf.now(items[3])])
    _ = try catalog.setMediaItemColorLabels([items[6]], label: .red)
    _ = try catalog.saveFingerprint(fingerprint("a"), of: items[7])

    let ids = shelf.folders.map(\.id)
    #expect(try catalog.annotatedItemIDsWithoutFingerprint(inFolders: [ids[0]]).sorted()
        == [items[0].id, items[5].id, items[6].id])
    #expect(try Set(catalog.annotatedItemIDsWithoutFingerprint(inFolders: ids))
        == [items[0].id, items[4].id, items[5].id, items[6].id])
    #expect(try catalog.annotatedItemIDsWithoutFingerprint(inFolders: []).isEmpty)
}

@Test func fakeCatalogSavesFingerprintsOnlyForTheFileThatWasRead() throws {
    try assertSavedFingerprintContract(FakeCatalog())
}

@Test func databaseSavesFingerprintsOnlyForTheFileThatWasRead() throws {
    try assertSavedFingerprintContract(try CatalogDatabase(path: ":memory:"))
}

@Test func fakeCatalogFindsLabeledItemsWithoutFingerprint() throws {
    try assertLabeledItemsContract(FakeCatalog())
}

@Test func databaseFindsLabeledItemsWithoutFingerprint() throws {
    try assertLabeledItemsContract(try CatalogDatabase(path: ":memory:"))
}

private extension MediaItem {
    func with(
        id: Int64? = nil, folderID: Int64? = nil, path: String? = nil,
        fileSize: Int64? = nil, modifiedAt: Int64? = nil
    ) throws -> MediaItem {
        try MediaItem(
            id: id ?? self.id, volumeID: volumeID, folderID: folderID ?? self.folderID, kind: kind,
            path: try path.map { try RelativePath($0) } ?? self.path, metadata: metadata,
            fileSize: fileSize ?? self.fileSize, modifiedAt: modifiedAt ?? self.modifiedAt,
            dateAdded: dateAdded, contentFingerprint: nil, isProvisional: isProvisional
        )
    }
}
