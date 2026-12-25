import ChidoriDomain
@testable import ChidoriServices
@testable import ChidoriPersistence

extension PhotoKeywords {
    struct AmbiguousName: Error {}

    /// What the user typed, if there is nothing to ask.
    func choices(typed: String) throws -> [KeywordChoice] {
        guard let choices = try all().read(KeywordPath.list(in: typed)).choices else { throw AmbiguousName() }
        return choices
    }

    /// Gives the photos what the user typed, if there is nothing to ask.
    func add(typed: String, to shown: [MediaItem]) throws -> KeywordChange {
        try add(choices(typed: typed), to: shown)
    }
}

extension MoveLibrary {
    var keywords: PhotoKeywords { PhotoKeywords(catalog: catalog.database, writer: catalog.database) }

    /// Gives keywords to an item as the catalog has it now.
    func give(_ typed: String, to item: MediaItem) throws {
        _ = try keywords.add(typed: typed, to: [item])
    }

    /// The names of an item's keywords, without those they are nested in.
    func names(_ item: MediaItem) throws -> Set<String> {
        let tree = try keywords.all()
        return Set(try keywords.counts(ofSelection: [item.id]).onAll.keys.compactMap { tree.keyword(id: $0)?.name.text })
    }

    /// The keywords of all items at a path, missing ones included, by item ID.
    func names(_ path: String) throws -> [Set<String>] {
        try items(path).sorted { $0.id < $1.id }.map(names)
    }
}

/// A library whose photo `inbox`, with the content "a", has the keyword Rome and no
/// label, and is hashed unless `isHashed` is false.
func makeInboxWithKeyword(isHashed: Bool = true) async throws -> MoveLibrary {
    let library = try MoveLibrary()
    library.nas.addFolders("Library/Inbox", "Library/Archive", "Library/Third")
    library.nas.addPhoto(inbox, "a")
    try await library.indexEverything()
    if isHashed { try await library.rescanAll() }
    try library.give("Rome", to: library.item(inbox))
    if isHashed {
        // As the app does right after each change.
        await library.indexer.readFingerprints(ofItems: [try library.item(inbox).id])
        await library.indexer.waitForFingerprints()
    }
    return library
}
