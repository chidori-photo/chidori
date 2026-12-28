// Covers which photos match in features/browsing/filter.feature.
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriPersistence

private typealias Catalog = CatalogStore & CatalogWriter & FolderTestSeeding & KeywordCatalog
    & ShuffleCatalog & FilterCatalog

/// Photos are named by letters, so that a test can say which of them it expects:
///
/// - Library: `r`, red
/// - Trip: `a` with Rome, `b` with Italy, `c` with Rome and Family and red, `d` blue, and
///   `u`, which is neither a photo nor a video
/// - Trip/Day: `e` with Forum and green, and `f` with Rome, whose file is missing
/// - Trip/Gone, a missing folder: `g` with Paris
///
/// Rome is nested in Italy, Forum in Rome, and Paris in France.
private struct Library {
    let catalog: any Catalog
    let root: Int64
    let trip: Int64
    let items: [String: MediaItem]
    let keywords: [String: Int64]

    init(_ kind: CatalogKind) throws {
        catalog = try #require(try kind.make() as? any Catalog)
        root = try catalog.addRootFolder(AddRootFolderCommand(
            volumeIdentity: try #require(VolumeIdentity(networkServer: "nas.local", share: "photos")),
            rootPath: try RelativePath("Library")
        )).id
        trip = try catalog.seedFolder(parentID: root, path: "Library/Trip", indexState: .indexed).id
        let day = try catalog.seedFolder(parentID: trip, path: "Library/Trip/Day", indexState: .indexed).id
        let gone = try catalog.seedFolder(parentID: trip, path: "Library/Trip/Gone", indexState: .indexed).id
        for (folder, path, names) in [
            (root, "Library", "r"), (trip, "Library/Trip", "abcdu"), (day, "Library/Trip/Day", "ef"),
            (gone, "Library/Trip/Gone", "g"),
        ] {
            try catalog.upsertMediaItems(names.map { name in
                try MediaItemDraft(
                    volumeID: 1, folderID: folder, kind: name == "u" ? .unsupported : .photo,
                    path: RelativePath("\(path)/\(name)"),
                    metadata: name == "u" ? .unsupported : .photo(PhotoMetadata()),
                    fileSize: 1, modifiedAt: 1, dateAdded: 1)
            })
        }
        _ = try catalog.markFolderMissing(folderID: gone)
        var items: [String: MediaItem] = [:]
        for folder in [root, trip, day, gone] {
            for item in try catalog.mediaItems(inFolder: folder) { items[item.displayName] = item }
        }
        self.items = items

        let photoKeywords = PhotoKeywords(catalog: catalog, writer: catalog)
        for (typed, names) in [
            ("Italy > Rome > Forum", "e"), ("Italy > Rome", "acf"), ("Italy", "b"), ("Family", "c"),
            ("France > Paris", "g"),
        ] {
            _ = try photoKeywords.add(typed: typed, to: names.compactMap { items[String($0)] })
        }
        keywords = Dictionary(uniqueKeysWithValues: try catalog.keywordTree().keywords.map { ($0.name.text, $0.id) })
        for (label, names) in [(Label.red, "rc"), (.blue, "d"), (.green, "e")] {
            _ = try catalog.setMediaItemColorLabels(ids: names.compactMap { items[String($0)]?.id }, label: label)
        }
        try catalog.markMediaItemsMissing(ids: [try #require(items["f"]).id])
    }

    func filter(_ names: [String], _ labels: Set<Label?> = []) throws -> MediaFilter {
        MediaFilter(keywordIDs: Set(try names.map { try #require(keywords[$0]) }), labels: labels)
    }

    /// The names of the matching items in alphabetical order.
    func matches(_ filter: MediaFilter, in population: Population) async throws -> String {
        let ids = try await catalog.itemIDs(matching: filter, in: population)
        let names = items.filter { ids.contains($0.value.id) }.keys.sorted()
        #expect(names.count == ids.count)
        return names.joined()
    }

    var whole: Population { Population(folderID: root, includesSubfolders: true) }
}

@Test(arguments: CatalogKind.allCases)
func aFilterFindsPhotosByKeywordsAndLabels(kind: CatalogKind) async throws {
    let library = try Library(kind)
    let cases: [(keywords: [String], labels: Set<Label?>, own: String, all: String)] = [
        // A keyword also finds those nested in it, at any depth, but not the other way.
        (["Italy"], [], "abc", "abcef"),
        (["Rome"], [], "ac", "acef"),
        (["Forum"], [], "", "e"),
        // Only the photo's folder is missing here.
        (["France"], [], "", "g"),
        // All keywords, but not necessarily through the same one.
        (["Rome", "Family"], [], "c", "c"),
        (["Italy", "Forum"], [], "", "e"),
        (["Family", "France"], [], "", ""),
        // Any of the labels, and no label is one of them.
        ([], [.red], "c", "cr"),
        ([], [.red, .blue], "cd", "cdr"),
        ([], [nil], "abu", "abfgu"),
        ([], [nil, .blue], "abdu", "abdfgu"),
        ([], [.purple], "", ""),
        ([], Set([nil] + Label.allCases.map(Optional.some)), "abcdu", "abcdefgru"),
        // Keywords and labels.
        (["Italy"], [.red, .green], "c", "ce"),
        (["Rome"], [nil], "a", "af"),
        (["Rome", "Family"], [.blue], "", ""),
        // Nothing to look for.
        ([], [], "abcdu", "abcdefgru"),
    ]
    for (keywords, labels, own, all) in cases {
        let filter = try library.filter(keywords, labels)
        #expect(try await library.matches(filter, in: Population(folderID: library.trip)) == own, "\(filter)")
        #expect(try await library.matches(filter, in: library.whole) == all, "\(filter)")
    }
}

@Test(arguments: CatalogKind.allCases)
func aFilterCoversWhatTheViewShows(kind: CatalogKind) async throws {
    let library = try Library(kind)
    for folderID in [library.root, library.trip] {
        for includesSubfolders in [false, true] {
            let population = Population(folderID: folderID, includesSubfolders: includesSubfolders)
            let shown = try await library.catalog.itemIDs(of: population, newerThan: nil, checkCancellation: {}).itemIDs
            #expect(try await library.catalog.itemIDs(matching: MediaFilter(), in: population) == Set(shown))
        }
    }
    await #expect(throws: CatalogError.folderNotFound(999)) {
        _ = try await library.catalog.itemIDs(matching: MediaFilter(labels: [nil]), in: Population(folderID: 999))
    }
}

/// No photo has it anymore, whatever else the filter asks for.
@Test(arguments: CatalogKind.allCases)
func aKeywordThatIsGoneFindsNothing(kind: CatalogKind) async throws {
    let library = try Library(kind)
    #expect(try await library.matches(MediaFilter(keywordIDs: [999]), in: library.whole) == "")
    var filter = try library.filter(["Italy"], [.red])
    #expect(try await library.matches(filter, in: library.whole) == "c")
    filter.keywordIDs.insert(999)
    #expect(try await library.matches(filter, in: library.whole) == "")
}

/// The window only has to ask again with the snapshot it has.
@Test(arguments: CatalogKind.allCases)
func aChangeShowsWhenTheViewIsFilteredAgain(kind: CatalogKind) async throws {
    let library = try Library(kind)
    let catalog = library.catalog
    let photoKeywords = PhotoKeywords(catalog: catalog, writer: catalog)
    func ids(_ names: String) -> [Int64] { names.compactMap { library.items[String($0)]?.id } }
    let snapshot = try MediaIDSnapshot(population: library.whole, itemIDs: ids("dgcfbeaur"))
    let filterItems = FilterMediaItems(catalog: catalog)
    func shown(_ filter: MediaFilter) async throws -> [Int64] {
        try await filterItems.execute(filter, in: snapshot).itemIDs
    }
    let rome = try library.filter(["Rome"])
    #expect(try await shown(rome) == ids("cfea"))

    _ = try photoKeywords.remove(try #require(library.keywords["Rome"]), from: catalog.mediaItems(ids: ids("c")))
    _ = try photoKeywords.add(typed: "Forum", to: catalog.mediaItems(ids: ids("d")))
    #expect(try await shown(rome) == ids("dfea"))

    let red = try library.filter([], [.red])
    #expect(try await shown(red) == ids("cr"))
    _ = try catalog.setMediaItemColorLabels(ids: ids("a"), label: .red)
    _ = try catalog.setMediaItemColorLabels(ids: ids("c"), label: nil)
    #expect(try await shown(red) == ids("ar"))
}

/// Scenario: Filtering by rating. A smart collection made of the filter finds the same.
@Test(arguments: CatalogKind.allCases)
func aFilterFindsPhotosByRating(kind: CatalogKind) async throws {
    let library = try Library(kind)
    let catalog = library.catalog
    let collections = try #require(catalog as? any SmartCollectionCatalog)
    // f is missing, u can't get a rating, and b, d, g and u have none.
    for (rating, names) in [
        (Rating.rejected, "ae"), (.stars(.one), "c"), (.stars(.three), "f"), (.stars(.five), "r"),
    ] {
        _ = try catalog.setMediaItemRatings(
            names.map { try #require(library.items[String($0)]) }, rating: rating)
    }
    let cases: [(rating: RatingFilter?, labels: Set<Label?>, names: String)] = [
        (.atLeast(.one), [], "cfr"), (.atLeast(.two), [], "fr"), (.atLeast(.three), [], "fr"),
        (.atLeast(.four), [], "r"), (.atLeast(.five), [], "r"),
        (.unrated, [], "bdgu"), (.rejected, [], "ae"), (.notRejected, [], "bcdfgru"),
        (nil, [], "abcdefgru"),
        // Together with the rest of the filter.
        (.atLeast(.one), [.red], "cr"), (.rejected, [.green], "e"), (.rejected, [.red], ""),
    ]
    for (rating, labels, names) in cases {
        let filter = MediaFilter(labels: labels, rating: rating)
        #expect(filter.isEmpty == (rating == nil && labels.isEmpty))
        #expect(try await library.matches(filter, in: library.whole) == names, "\(filter)")
        guard !filter.isEmpty else { continue }
        // What Save Filter as Smart Collection… saves.
        let collection = try catalog.createSmartCollection(
            named: CollectionName("\(filter)".prefix(100).description), rules: RuleTree(filter, in: library.whole))
        let ids = Set(try await collections.itemIDs(inSmartCollection: collection.id))
        #expect(library.items.filter { ids.contains($0.value.id) }.keys.sorted().joined() == names, "\(filter)")
        try catalog.deleteSmartCollection(collection.id)
    }
    let both = try library.filter(["Rome"])
    #expect(try await library.matches(
        MediaFilter(keywordIDs: both.keywordIDs, rating: .rejected), in: library.whole) == "ae")
}
