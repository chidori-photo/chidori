// Covers which photos are read after a check in features/app/scheduled-rescans.feature.
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriPersistence

private func assertUnhashedItemsContract(_ catalog: any CatalogStore & CatalogWriter) throws {
    let identity = try #require(VolumeIdentity(networkServer: "nas.local", share: "photos"))
    let root = try catalog.addRootFolder(
        AddRootFolderCommand(volumeIdentity: identity, rootPath: try RelativePath("Library"))
    )
    let folder = try catalog.upsertFolder(
        volumeID: root.volumeID, parentID: root.id,
        path: try RelativePath("Library/Trip"), foundBy: .indexJob
    )
    @discardableResult
    func save(_ name: String, size: Int64, hash: String? = nil, isProvisional: Bool = true) throws -> Int64 {
        try catalog.upsertMediaItems([MediaItemDraft(
            volumeID: root.volumeID,
            folderID: folder.id,
            kind: .photo,
            path: try RelativePath("Library/Trip/" + name),
            metadata: .photo(try PhotoMetadata(width: 10, height: 10)),
            fileSize: size,
            modifiedAt: 1_000,
            dateAdded: 1_000,
            contentFingerprint: try hash.map {
                try ContentFingerprint(fileSize: size, sha256: String(repeating: $0, count: 64))
            },
            isProvisional: isProvisional
        )])
        return try #require(try catalog.mediaItems(inFolder: folder.id).first { $0.displayName == name }?.id)
    }
    let small = try save("a.jpg", size: 100)
    let large = try save("b.jpg", size: 200)
    let hashed = try save("c.jpg", size: 100, hash: "a", isProvisional: false)
    let gone = try save("d.jpg", size: 100)
    try catalog.markMediaItemsMissing(ids: [gone])

    #expect(try Set(catalog.itemIDsWithoutFingerprint(inFolders: [root.id, folder.id])) == [small, large])
    #expect(try catalog.itemIDsWithoutFingerprint(inFolders: [root.id]).isEmpty)
    #expect(try catalog.itemIDsWithoutFingerprint(fileSizes: [100, 300]) == [small])

    // Of size 100, only `small` counts: the others have a fingerprint or are missing.
    let another = try save("h.jpg", size: 200)
    func sizes(ofAtMost limit: Int, in folderIDs: [Int64]) throws -> Set<Int64> {
        try catalog.fileSizes(among: [100, 200, 300], ofAtMost: limit, withoutFingerprintInFolders: folderIDs)
    }
    #expect(try sizes(ofAtMost: 0, in: [root.id, folder.id]) == [300])
    #expect(try sizes(ofAtMost: 1, in: [root.id, folder.id]) == [100, 300])
    #expect(try sizes(ofAtMost: 2, in: [root.id, folder.id]) == [100, 200, 300])
    #expect(try sizes(ofAtMost: 0, in: [root.id]) == [100, 200, 300])
    #expect(try catalog.fileSizes(among: [], ofAtMost: 1, withoutFingerprintInFolders: [folder.id]).isEmpty)
    try catalog.markMediaItemsMissing(ids: [another])
    #expect(try sizes(ofAtMost: 1, in: [folder.id]) == [100, 200, 300])

    // Two empty files are no copies. `gone` and `another` are missing, but they share their size too.
    _ = try save("i.jpg", size: 0)
    _ = try save("j.jpg", size: 0)
    _ = try save("k.jpg", size: 300)
    var steps: [[Int64]] = []
    var last: SizePosition?
    repeat {
        let step = try catalog.itemsOfSharedSizes(after: last, limit: 2)
        steps.append(step.items.map(\.id))
        last = step.last
        try #require(steps.count < 10)
    } while last != nil
    // It looks at two items each time: `small` and `hashed`, then `gone` and `large`, then `another` and `k.jpg`.
    #expect(steps == [[small, hashed], [large], [], []])
    let all = try catalog.itemsOfSharedSizes(after: nil, limit: 100)
    #expect(all.last == nil)
    let shape = FileShape(fileSize: 100, width: 10, height: 10)
    #expect(all.items == [
        ItemOfSharedSize(id: small, shape: shape, hasFingerprint: false),
        ItemOfSharedSize(id: hashed, shape: shape, hasFingerprint: true),
        ItemOfSharedSize(id: large, shape: FileShape(fileSize: 200, width: 10, height: 10), hasFingerprint: false),
    ])

    // Only missing photos that a new one can be: with a fingerprint, and compared or labeled.
    #expect(try catalog.missingFileSizesToMatch(inFolders: [folder.id]).isEmpty)
    let compared = try save("e.jpg", size: 500, hash: "b", isProvisional: false)
    let new = try save("f.jpg", size: 600, hash: "c")
    let labeled = try save("g.jpg", size: 700, hash: "d")
    _ = try catalog.setMediaItemColorLabel(itemID: labeled, label: .red)
    #expect(try catalog.missingFileSizesToMatch(inFolders: [folder.id]).isEmpty)
    try catalog.markMediaItemsMissing(ids: [compared, new, labeled])
    #expect(try catalog.missingFileSizesToMatch(inFolders: [root.id, folder.id]) == [500, 700])
    #expect(try catalog.missingFileSizesToMatch(inFolders: [root.id]).isEmpty)
}

@Test func fakeCatalogFindsUnhashedItems() throws {
    try assertUnhashedItemsContract(FakeCatalog())
}

@Test func databaseFindsUnhashedItems() throws {
    try assertUnhashedItemsContract(try CatalogDatabase(path: ":memory:"))
}
