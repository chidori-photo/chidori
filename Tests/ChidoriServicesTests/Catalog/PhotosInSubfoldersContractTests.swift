// Scenario: What counts as photos in the subfolders, in features/browsing/subfolders.feature.
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriPersistence

private func assertFindsPhotosInSubfolders(_ catalog: any CatalogStore & CatalogWriter) throws {
    let identity = try #require(VolumeIdentity(networkServer: "nas.local", share: "photos"))
    let root = try catalog.addRootFolder(
        AddRootFolderCommand(volumeIdentity: identity, rootPath: try RelativePath("Library")))
    func folder(_ path: String, in parentID: Int64) throws -> Folder {
        try catalog.upsertFolder(
            volumeID: root.volumeID, parentID: parentID, path: try RelativePath(path), indexState: .indexed)
    }
    func save(_ name: String, _ kind: MediaKind, _ metadata: TechnicalMetadata, in folder: Folder) throws {
        try catalog.upsertMediaItems([MediaItemDraft(
            volumeID: folder.volumeID, folderID: folder.id, kind: kind,
            path: try RelativePath("\(folder.path.displayPath)/\(name)"), metadata: metadata,
            fileSize: 1, modifiedAt: 1, dateAdded: 1)])
    }
    let photo = TechnicalMetadata.photo(try PhotoMetadata())
    let trips = try folder("Library/Trips", in: root.id)
    let rome = try folder("Library/Trips/Rome", in: trips.id)
    let day = try folder("Library/Trips/Rome/Day", in: rome.id)
    let other = try folder("Library/Other", in: root.id)

    #expect(try !catalog.hasPhotosInSubfolders(of: trips.id))
    // Its own don't count, and neither do those beside it.
    try save("own.jpg", .photo, photo, in: trips)
    try save("beside.jpg", .photo, photo, in: other)
    try save("notes.txt", .unsupported, .unsupported, in: day)
    try save("gone.jpg", .photo, photo, in: day)
    let gone = try #require(try catalog.mediaItems(inFolder: day.id).first { $0.displayName == "gone.jpg" })
    try catalog.markMediaItemsMissing(ids: [gone.id])
    #expect(try !catalog.hasPhotosInSubfolders(of: trips.id))
    try save("clip.mkv", .video, .video(try VideoMetadata()), in: day)
    #expect(try catalog.hasPhotosInSubfolders(of: trips.id))
    #expect(try catalog.hasPhotosInSubfolders(of: rome.id))
    #expect(try !catalog.hasPhotosInSubfolders(of: day.id))
}

@Test func fakeCatalogFindsPhotosInSubfolders() throws {
    try assertFindsPhotosInSubfolders(FakeCatalog())
}

@Test func databaseFindsPhotosInSubfolders() throws {
    try assertFindsPhotosInSubfolders(try CatalogDatabase(path: ":memory:"))
}
