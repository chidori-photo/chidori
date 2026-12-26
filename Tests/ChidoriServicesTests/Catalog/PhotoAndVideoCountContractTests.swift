// Covers the numbers in The message says what is indexed and what is left in
// features/indexing/indexing-flow.feature.
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriPersistence

private func assertCountsPhotosAndVideos(_ catalog: any CatalogStore & CatalogWriter) throws {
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
    let travel = try folder("Library/Travel", in: root.id)
    let rome = try folder("Library/Travel/Rome", in: travel.id)
    let photo = TechnicalMetadata.photo(try PhotoMetadata())
    try save("a.jpg", .photo, photo, in: travel)
    try save("b.mkv", .video, .video(try VideoMetadata()), in: travel)
    try save("notes.txt", .unsupported, .unsupported, in: travel)
    try save("gone.jpg", .photo, photo, in: travel)
    let gone = try #require(try catalog.mediaItems(inFolder: travel.id).first { $0.displayName == "gone.jpg" })
    try catalog.markMediaItemsMissing(ids: [gone.id])
    try save("c.jpg", .photo, photo, in: rome)

    #expect(try catalog.photoAndVideoCount(inFolders: [travel.id]) == 2)
    #expect(try catalog.photoAndVideoCount(inFolders: [travel.id, rome.id]) == 3)
    #expect(try catalog.photoAndVideoCount(inFolders: [root.id]) == 0)
    #expect(try catalog.photoAndVideoCount(inFolders: []) == 0)
}

@Test func fakeCatalogCountsPhotosAndVideos() throws {
    try assertCountsPhotosAndVideos(FakeCatalog())
}

@Test func databaseCountsPhotosAndVideos() throws {
    try assertCountsPhotosAndVideos(try CatalogDatabase(path: ":memory:"))
}
