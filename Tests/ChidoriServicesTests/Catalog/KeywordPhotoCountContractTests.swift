// Covers "The number of a keyword" in features/labeling/keyword-counts.feature.
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriPersistence

private typealias Catalog = CatalogStore & CatalogWriter & KeywordCatalog & PhotoCountCatalog

@Test(arguments: CatalogKind.allCases)
func aKeywordCountsThePhotosAndVideosThatAreThere(kind: CatalogKind) async throws {
    let catalog = try #require(try kind.make() as? any Catalog)
    let keywords = PhotoKeywords(catalog: catalog, writer: catalog)
    let count = CountPhotosOfKeywords(catalog: catalog)
    #expect(try await count.execute().isEmpty)

    let root = try catalog.addRootFolder(AddRootFolderCommand(
        volumeIdentity: try #require(VolumeIdentity(networkServer: "nas.local", share: "photos")),
        rootPath: try RelativePath("Library")
    ))
    func save(_ name: String, _ metadata: TechnicalMetadata, _ kind: MediaKind) throws {
        try catalog.upsertMediaItems([MediaItemDraft(
            volumeID: root.volumeID, folderID: root.id, kind: kind, path: RelativePath("Library/\(name)"),
            metadata: metadata, fileSize: 100, modifiedAt: 1_000, dateAdded: 1
        )])
    }
    let photo = TechnicalMetadata.photo(try PhotoMetadata())
    for name in ["a", "b", "c", "d"] { try save(name, photo, .photo) }
    try save("e", .video(try VideoMetadata(durationMilliseconds: 1_000)), .video)
    func item(_ name: String) throws -> MediaItem {
        try #require(try catalog.mediaItems(inFolder: root.id).first { $0.displayName == name })
    }
    func numbers() async throws -> [String: Int] {
        let tree = try keywords.all()
        return Dictionary(uniqueKeysWithValues: try await count.execute().map { id, number in
            (tree.path(of: id).map(\.name.text).joined(separator: " > "), number)
        })
    }
    _ = try keywords.add(typed: "Italy > Rome > Forum, Italy > Food", to: [item("a")])
    _ = try keywords.add(typed: "Italy", to: [item("a"), item("b"), item("e")])
    _ = try keywords.add(typed: "Italy > Rome", to: [item("c"), item("d")])
    let before = ["Italy": 5, "Italy > Rome": 3, "Italy > Rome > Forum": 1, "Italy > Food": 1]
    #expect(try await numbers() == before)

    // Its file is something else now, but it keeps its keyword.
    try save("c", .unsupported, .unsupported)
    try catalog.markMediaItemsMissing(ids: [item("d").id])
    #expect(try await numbers() == before.merging(["Italy": 3, "Italy > Rome": 1]) { $1 })

    _ = try keywords.remove(#require(try keywords.all().keywords.first { $0.name.text == "Food" }).id, from: [item("a")])
    #expect(try await numbers()["Italy > Food"] == 0)
}
