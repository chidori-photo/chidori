// Covers what counts in features/browsing/photo-counts.feature.
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriPersistence

private typealias Catalog = CatalogStore & CatalogWriter & FolderTestSeeding & PhotoCountCatalog

private func draft(_ name: String, _ kind: MediaKind, in folder: Folder) throws -> MediaItemDraft {
    let metadata: TechnicalMetadata = switch kind {
    case .photo: .photo(try PhotoMetadata())
    case .video: .video(try VideoMetadata(durationMilliseconds: 1_000))
    case .unsupported: .unsupported
    }
    return try MediaItemDraft(
        volumeID: folder.volumeID, folderID: folder.id, kind: kind,
        path: RelativePath("\(folder.path.displayPath)/\(name)"),
        metadata: metadata, fileSize: 1, modifiedAt: 1, dateAdded: 1)
}

@Test(arguments: CatalogKind.allCases)
func photosAndVideosThatAreThereCount(kind: CatalogKind) async throws {
    let catalog = try #require(try kind.make() as? any Catalog)
    let root = try catalog.addRootFolder(AddRootFolderCommand(
        volumeIdentity: try #require(VolumeIdentity(networkServer: "nas.local", share: "photos")),
        rootPath: try RelativePath("Library")
    )).id
    func seed(_ path: String, in parent: Int64, _ state: IndexState = .indexed) throws -> Folder {
        try catalog.seedFolder(parentID: parent, path: "Library/\(path)", indexState: state)
    }
    let trips = try seed("Trips", in: root)
    let rome = try seed("Trips/Rome", in: trips.id)
    let gone = try seed("Trips/Gone", in: trips.id)
    let empty = try seed("Empty", in: root)
    let later = try seed("Later", in: root, .notIndexed)
    try catalog.upsertMediaItems([
        draft("a.jpg", .photo, in: trips), draft("b.mkv", .video, in: trips), draft("c.xyz", .unsupported, in: trips),
        draft("d.jpg", .photo, in: rome), draft("e.jpg", .photo, in: rome), draft("f.jpg", .photo, in: rome),
        draft("g.jpg", .photo, in: gone),
    ])
    let missing = try #require(try catalog.mediaItems(inFolder: rome.id).first { $0.displayName == "f.jpg" })
    try catalog.markMediaItemsMissing(ids: [missing.id])
    _ = try catalog.markFolderMissing(folderID: gone.id)

    let counts = try await catalog.photoCounts()
    #expect(counts.map(\.folderID) == [root, trips.id, rome.id, gone.id, empty.id, later.id])
    #expect(counts.map(\.parentID) == [nil, root, trips.id, trips.id, root, root])
    #expect(counts.map(\.count) == [nil, 2, 2, nil, 0, nil])
    #expect(try await CountPhotosInFolders(catalog: catalog).execute()
        == [root: 4, trips.id: 4, rome.id: 2, empty.id: 0])

    // It came back. Its photo isn't found yet, so nobody knows how many it has.
    _ = try catalog.upsertFolder(
        volumeID: gone.volumeID, parentID: trips.id, path: gone.path, otherName: nil, indexState: .notIndexed)
    #expect(try await catalog.photoCounts().map(\.count) == [nil, 2, 2, nil, 0, nil])
}
