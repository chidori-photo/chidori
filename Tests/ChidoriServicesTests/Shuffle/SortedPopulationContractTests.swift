// Covers the order across folders in features/browsing/sort-order.feature.
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriPersistence

private typealias Catalog = CatalogStore & CatalogWriter & ShuffleCatalog & FolderTestSeeding

/// Folders and photos made up from a seed: equal names in different folders and,
/// for missing photos, in the same one; equal and missing dates; names that differ
/// only by case or Unicode form.
private struct MadeUpLibrary {
    /// Parents come first. Some characters come before `/`, so comparing whole paths
    /// would order these folders in another way than comparing the folders.
    private static let folderPaths = [
        "Library", "Library/Trip", "Library/Trip/Day", "Library/Trip 2", "Library/Trip!",
        "Library/trip-3", "Library/Trip/Day/E\u{301}te\u{301}", "Library/\u{C9}t\u{E9}",
        "Library/Zoo", "Library/Zoo/\u{1F600}", "Library/Zoo/\u{FF21}",
    ]
    /// The last two are in another order in UTF-16 than in UTF-8.
    private static let names = [
        "IMG 1.jpg", "img 1.JPG", "IMG-1.jpg", "IMG_1.jpg", "IMG 10.jpg", "\u{C9}.jpg", "e\u{301}.jpg",
        "e.jpg", "\u{DF}.jpg", "ss.jpg", "Z.jpg", "\u{FF21}.jpg", "\u{1F600}.jpg",
    ]

    let catalog: any Catalog
    let folders: [Folder]

    init(_ kind: CatalogKind, seed: UInt64) throws {
        let catalog: any Catalog = switch kind {
        case .fake: FakeCatalog()
        case .grdb: try CatalogDatabase(path: ":memory:")
        }
        self.catalog = catalog
        let root = try catalog.addRootFolder(AddRootFolderCommand(
            volumeIdentity: try #require(VolumeIdentity(networkServer: "nas.local", share: "photos")),
            rootPath: try RelativePath(Self.folderPaths[0])))
        var ids = [Self.folderPaths[0]: root.id]
        for path in Self.folderPaths.dropFirst() {
            let parent = path.split(separator: "/").dropLast().joined(separator: "/")
            ids[path] = try catalog.seedFolder(
                parentID: try #require(ids[parent]), path: path, indexState: .indexed).id
        }
        folders = try ids.values.sorted().map { try #require(try catalog.folder(id: $0)) }

        var random = SplitMix64(seed: seed)
        func pick<Value>(_ values: [Value]) -> Value { values[Int(random.next() % UInt64(values.count))] }
        for size in 1...150 {
            let folder = pick(folders)
            let path = try RelativePath("\(folder.path.displayPath)/\(pick(Self.names))")
            // Another photo at the path of a missing one is a new item.
            let sameName = try catalog.mediaItems(inFolder: folder.id)
                .filter { !$0.isMissing && $0.path.canonicalKey == path.canonicalKey }
            try catalog.markMediaItemsMissing(ids: sameName.map(\.id))
            try catalog.upsertMediaItems([
                try MediaItemDraft(
                    volumeID: folder.volumeID, folderID: folder.id, kind: .photo, path: path,
                    metadata: .photo(try PhotoMetadata(captureDate: pick([nil, 0, 100, 200]))),
                    fileSize: Int64(size), modifiedAt: pick([100, 200, 300]), dateAdded: pick([10, 20, 30])),
            ])
        }
        // Everything in a missing folder is missing too.
        _ = try catalog.markFolderMissing(folderID: try #require(ids["Library/Trip/Day"]))
    }

    func items(of population: Population) throws -> [MediaItem] {
        let open = try #require(folders.first { $0.id == population.source.folderID })
        return try folders
            .filter { $0.id == open.id || population.includesSubfolders && $0.path.isInside(open.path) }
            .flatMap { try catalog.mediaItems(inFolder: $0.id) }
    }
}

@Test(arguments: CatalogKind.allCases, [1, 2, 3, 4] as [UInt64])
private func theCatalogSortsAsTheDomainDoes(kind: CatalogKind, seed: UInt64) async throws {
    let library = try MadeUpLibrary(kind, seed: seed)
    let all = try library.items(of: Population(folderID: library.folders[0].id, includesSubfolders: true))
    #expect(all.count == 150)
    #expect(all.contains(where: \.isMissing) && all.contains { !$0.isMissing })

    for folder in library.folders {
        for includesSubfolders in [false, true] {
            let population = Population(folderID: folder.id, includesSubfolders: includesSubfolders)
            let items = try library.items(of: population)
            for order in StoredSortOrder.allCases {
                let read = try await library.catalog.sortedItemIDs(of: population, by: order)
                #expect(
                    read.itemIDs == FolderSort.sorted(items, by: order).map(\.id),
                    "\(folder.path.displayPath), \(includesSubfolders), \(order)")
                #expect(read.lastItemID == all.map(\.id).max())
            }
        }
    }
}

@Test(arguments: CatalogKind.allCases)
func anUnknownFolderCannotBeSorted(kind: CatalogKind) async throws {
    let catalog = try MadeUpLibrary(kind, seed: 1).catalog
    for includesSubfolders in [false, true] {
        await #expect(throws: CatalogError.folderNotFound(999)) {
            _ = try await catalog.sortedItemIDs(
                of: Population(folderID: 999, includesSubfolders: includesSubfolders), by: .filename)
        }
    }
}

@Test(arguments: CatalogKind.allCases)
func aSortedReadOfACanceledTaskThrowsCancellation(kind: CatalogKind) async throws {
    let library = try MadeUpLibrary(kind, seed: 1)
    let catalog = library.catalog
    let population = Population(folderID: library.folders[0].id, includesSubfolders: true)
    await #expect(throws: CancellationError.self) {
        // Cancels itself, so that no timing is involved.
        withUnsafeCurrentTask { $0?.cancel() }
        _ = try await catalog.sortedItemIDs(of: population, by: .filename)
    }
}
