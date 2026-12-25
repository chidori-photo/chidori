// Covers the search for twins in features/labeling/labels-and-moves.feature.
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriPersistence

/// Two folders of photos, some of them with the same size and time.
private struct Twins {
    let catalog: any CatalogStore & CatalogWriter
    let folders: [Folder]

    init(_ kind: CatalogKind) throws {
        catalog = try kind.make()
        let identity = try #require(VolumeIdentity(networkServer: "nas.local", share: "photos"))
        let root = try catalog.addRootFolder(
            AddRootFolderCommand(volumeIdentity: identity, rootPath: try RelativePath("Library"))
        )
        var folders: [Folder] = []
        for name in ["A", "B"] {
            folders.append(try catalog.upsertFolder(
                volumeID: root.volumeID, parentID: root.id,
                path: try RelativePath("Library/\(name)"), indexState: .indexing
            ))
        }
        self.folders = folders
    }

    /// Adds a photo and returns its ID.
    func add(
        _ name: String, in folder: Int = 0, size: Int64 = 100, at time: Int64 = 1_000, hash: String? = nil,
        label: Label? = nil, isMissing: Bool = false
    ) throws -> Int64 {
        let folder = folders[folder]
        try catalog.upsertMediaItems([MediaItemDraft(
            volumeID: folder.volumeID,
            folderID: folder.id,
            kind: .photo,
            path: try RelativePath("\(folder.path.displayPath)/\(name)"),
            metadata: .photo(try PhotoMetadata(width: 10, height: 10)),
            fileSize: size,
            modifiedAt: time,
            dateAdded: 1_000,
            contentFingerprint: try hash.map {
                try ContentFingerprint(fileSize: size, sha256: String(repeating: $0, count: 64))
            },
            isProvisional: true
        )])
        let item = try #require(try catalog.mediaItems(inFolder: folder.id).last { $0.displayName == name })
        if let label {
            // It is read right after that.
            try catalog.confirmFingerprints(of: catalog.setMediaItemColorLabels([item], label: label).items)
        }
        if isMissing { try catalog.markMediaItemsMissing(ids: [item.id]) }
        return item.id
    }
}

@Test(arguments: CatalogKind.allCases)
func twinsHaveTheSameSizeAndSecondButNotTheSameContent(kind: CatalogKind) throws {
    let twins = try Twins(kind)
    let a = try twins.add("a.jpg", at: 1_000, hash: "a")
    let b = try twins.add("b.jpg", in: 1, at: 1_999, hash: "b")
    let size = try twins.add("size.jpg", size: 101, at: 1_000, hash: "c")
    let later = try twins.add("later.jpg", at: 2_000, hash: "d")
    let copies = [
        try twins.add("original.jpg", size: 200, hash: "e"), try twins.add("copy.jpg", in: 1, size: 200, hash: "e"),
    ]
    let unread = try twins.add("unread.jpg", size: 300, hash: "e")
    _ = try twins.add("unread2.jpg", size: 300)
    // Rounded down also before 1970: this is second -1 and not 0.
    let before = try twins.add("before.jpg", size: 400, at: -1, hash: "a")
    _ = try twins.add("after.jpg", size: 400, at: 1, hash: "b")
    let old = try twins.add("old.jpg", size: 500, at: -1, hash: "a")
    _ = try twins.add("old2.jpg", size: 500, at: -1_000, hash: "b")

    let all = [a, b, size, later, unread, before, old] + copies
    func found(_ ids: [Int64], includingCopies: Bool = false) throws -> Set<Int64> {
        try twins.catalog.itemIDsWithTwins(among: ids, includingCopies: includingCopies)
    }
    #expect(try found(all) == [a, b, unread, old])
    #expect(try found(all, includingCopies: true) == Set([a, b, unread, old] + copies))
    #expect(try found([a]) == [a])
    #expect(try found([]).isEmpty)
}

/// The photo of one that is missing can be in the place of the other.
@Test(arguments: CatalogKind.allCases)
func aMissingItemIsATwinToo(kind: CatalogKind) throws {
    let twins = try Twins(kind)
    let present = try twins.add("a.jpg", hash: "a")
    let missing = try twins.add("b.jpg", in: 1, hash: "b", isMissing: true)
    #expect(try twins.catalog.itemIDsWithTwins(among: [present, missing], includingCopies: false) == [present, missing])
}

@Test(arguments: CatalogKind.allCases)
func onlyThePresentTwinsOfMissingItemsAreFound(kind: CatalogKind) throws {
    let twins = try Twins(kind)
    let missing = try twins.add("missing.jpg", hash: "a", isMissing: true)
    let other = try twins.add("other.jpg", hash: "b", isMissing: true)
    let present = [
        try twins.add("1.jpg", hash: "c"), try twins.add("2.jpg", in: 1), try twins.add("3.jpg", in: 1, hash: "d"),
    ]
    let copy = try twins.add("copy.jpg", hash: "a")
    _ = try twins.add("size.jpg", size: 101, hash: "c")

    func found(_ ids: [Int64], limit: Int = 100) throws -> [Int64] {
        try twins.catalog.presentTwinIDs(ofMissingItems: ids, limit: limit)
    }
    #expect(try found([missing]) == present)
    #expect(try found([missing], limit: 2) == Array(present.prefix(2)))
    // The copy of one is a twin of the other.
    #expect(try found([missing, other]) == present + [copy])
    #expect(try found([present[0]]).isEmpty)
    #expect(try found([]).isEmpty)
}

@Test(arguments: CatalogKind.allCases)
func labeledItemsWithAFingerprintAreFoundByFolder(kind: CatalogKind) throws {
    let twins = try Twins(kind)
    let present = try twins.add("a.jpg", hash: "a", label: .red)
    let missing = try twins.add("b.jpg", hash: "b", label: .red, isMissing: true)
    let elsewhere = try twins.add("c.jpg", in: 1, hash: "c", label: .blue)
    _ = try twins.add("unlabeled.jpg", hash: "d")
    _ = try twins.add("unread.jpg", label: .red)
    let keyword = try twins.add("keyword.jpg", hash: "e")
    let item = try #require(try twins.catalog.mediaItems(ids: [keyword]).first)
    let rome = KeywordChoice.new(KeywordPath(try KeywordName("Rome")), inside: nil)
    _ = try twins.catalog.addKeywords([rome], to: [item])

    let ids = twins.folders.map(\.id)
    func found(_ folders: [Int64], areMissing: Bool) throws -> [Int64] {
        try twins.catalog.annotatedItemIDsWithFingerprint(inFolders: folders, areMissing: areMissing).sorted()
    }
    #expect(try found([ids[0]], areMissing: false) == [present, keyword])
    #expect(try found(ids, areMissing: false) == [present, elsewhere, keyword])
    #expect(try found(ids, areMissing: true) == [missing])
}
