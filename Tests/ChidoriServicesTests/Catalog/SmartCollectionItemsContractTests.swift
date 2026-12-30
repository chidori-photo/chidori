// Covers which photos are found in features/collections/smart-collections.feature, and that a
// saved filter finds the same in features/collections/collections-in-the-sidebar.feature. Also "What
// counts" and "Only what a change can matter to is counted again" in
// features/collections/collection-counts.feature.
import Foundation
import GRDB
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriPersistence

private typealias Catalog = CatalogStore & CatalogWriter & FolderTestSeeding & KeywordCatalog & SmartCollectionCatalog
    & FilterCatalog & PhotoCountCatalog

/// Items are named by letters, so that a test can say which of them it expects:
///
/// - Library: `r`, red, taken at 100
/// - Trip: `a` with Rome at 200, `b` with Italy at 300, `c` with Rome and Family and red,
///   the video `v`, blue, at 200, and `u`, which is neither a photo nor a video
/// - Trip/Day: `f` with Rome, whose file is missing
/// - Trip/Gone, a missing folder: `g`
///
/// `a` and `f` are rejected, and `r` and `b` have stars. Rome is nested in Italy. Whatever isn't mentioned has no label, rating, keyword or date.
private struct Library {
    let catalog: any Catalog
    let trip: Int64
    let names: [Int64: String]
    let keywords: [String: Int64]

    init(_ kind: CatalogKind) throws {
        // Closures can't use `self.catalog` before all properties have a value.
        let catalog = try #require(try kind.make() as? any Catalog)
        self.catalog = catalog
        let root = try catalog.addRootFolder(AddRootFolderCommand(
            volumeIdentity: try #require(VolumeIdentity(networkServer: "nas.local", share: "photos")),
            rootPath: try RelativePath("Library")
        )).id
        trip = try catalog.seedFolder(parentID: root, path: "Library/Trip", indexState: .indexed).id
        let day = try catalog.seedFolder(parentID: trip, path: "Library/Trip/Day", indexState: .indexed).id
        let gone = try catalog.seedFolder(parentID: trip, path: "Library/Trip/Gone", indexState: .indexed).id
        let dates: [Character: Int64] = ["r": 100, "a": 200, "b": 300, "v": 200]
        for (folder, path, letters) in [
            (root, "Library", "r"), (trip, "Library/Trip", "abcvu"), (day, "Library/Trip/Day", "f"),
            (gone, "Library/Trip/Gone", "g"),
        ] {
            try catalog.upsertMediaItems(letters.map { name in
                let metadata: TechnicalMetadata = switch name {
                case "u": .unsupported
                case "v": .video(try VideoMetadata(captureDate: dates[name]))
                default: .photo(try PhotoMetadata(captureDate: dates[name]))
                }
                return try MediaItemDraft(
                    volumeID: 1, folderID: folder, kind: metadata.kind, path: RelativePath("\(path)/\(name)"),
                    metadata: metadata, fileSize: 1, modifiedAt: 1, dateAdded: 1)
            })
        }
        let items = try [root, trip, day, gone].flatMap { try catalog.mediaItems(inFolder: $0) }
        names = Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0.displayName) })
        let photoKeywords = PhotoKeywords(catalog: catalog, writer: catalog)
        for (typed, given) in [("Italy > Rome", "acf"), ("Italy", "b"), ("Family", "c")] {
            _ = try photoKeywords.add(typed: typed, to: items.filter { given.contains($0.displayName) })
        }
        keywords = Dictionary(uniqueKeysWithValues: try catalog.keywordTree().keywords.map { ($0.name.text, $0.id) })
        for (label, given) in [(Label.red, "rc"), (.blue, "v")] {
            _ = try catalog.setMediaItemColorLabels(
                ids: items.filter { given.contains($0.displayName) }.map(\.id), label: label)
        }
        for (rating, given) in [(Rating.rejected, "af"), (.stars(.one), "rb")] {
            _ = try catalog.setMediaItemRatings(items.filter { given.contains($0.displayName) }, rating: rating)
        }
        try catalog.markMediaItemsMissing(ids: items.filter { $0.displayName == "f" }.map(\.id))
        _ = try catalog.markFolderMissing(folderID: gone)
    }

    func keyword(_ name: String, nested: Bool = true) throws -> CollectionRule {
        .keyword(try #require(keywords[name]), includesNested: nested)
    }

    /// Without a name, it gets one that no other has.
    func create(_ rule: CollectionRule, _ name: String? = nil) throws -> SmartCollection {
        let name = try name ?? "Some \(catalog.smartCollections().count)"
        return try catalog.createSmartCollection(named: CollectionName(name), rules: RuleTree(rule))
    }

    /// The names of the items in alphabetical order.
    func items(_ collection: SmartCollection) async throws -> String {
        let ids = try await catalog.itemIDs(inSmartCollection: collection.id)
        return ids.compactMap { names[$0] }.sorted().joined()
    }
}

private func path(_ typed: String) throws -> CollectionRule {
    .pathContains(try #require(PathText(typed)))
}

private func number(_ value: Int) throws -> NumberOfKeywords { try #require(NumberOfKeywords(value)) }

private func captured(_ from: Int64?, _ before: Int64?) throws -> CollectionRule {
    .captured(try #require(CaptureDateRange(from: from, before: before)))
}

/// "A smart collection after a keyword was moved" in features/labeling/edit-keywords.feature.
@Test(arguments: CatalogKind.allCases)
func aSmartCollectionFollowsAKeywordThatWasMoved(kind: CatalogKind) async throws {
    let library = try Library(kind)
    let (italy, family) = (try library.create(library.keyword("Italy")), try library.create(library.keyword("Family")))
    let rome = try library.create(library.keyword("Rome"))
    let familyAlone = try library.create(library.keyword("Family", nested: false))
    _ = try library.catalog.moveKeyword(
        #require(library.keywords["Rome"]), into: #require(library.keywords["Family"]))
    #expect(try await library.items(italy) == "b")
    #expect(try await library.items(family) == "acf")
    #expect(try await library.items(rome) == "acf")
    #expect(try await library.items(familyAlone) == "c")
}

@Test(arguments: CatalogKind.allCases)
func everyRuleFindsItsItemsAndNotFindsAllOthers(kind: CatalogKind) async throws {
    let library = try Library(kind)
    let printed = try library.create(.label(.red))
    let cases: [(CollectionRule, String)] = [
        (.label(.red), "cr"), (.label(nil), "abfgu"), (.label(.green), ""),
        (.rejected, "af"), (.stars(atLeast: .one), "br"), (.stars(atLeast: .two), ""), (.any([.rejected, .label(.red)]), "acfr"),
        // Nested keywords count only if the rule says so, and never the other way around.
        (try library.keyword("Italy"), "abcf"), (try library.keyword("Italy", nested: false), "b"),
        (try library.keyword("Rome"), "acf"), (.noKeyword, "gruv"),
        // The start belongs to the range, and the end doesn't.
        (try captured(200, 300), "av"), (try captured(200, nil), "abv"), (try captured(nil, 200), "r"),
        (.kind(.photo), "abcfgr"), (.kind(.video), "v"), (.kind(.unsupported), "u"),
        // Missing photos and those in missing folders are in it, as with a filter.
        (.folder(library.trip, includesSubfolders: true), "abcfguv"),
        (.folder(library.trip, includesSubfolders: false), "abcuv"),
        (.collection(printed.id), "cr"),
        (.all([.label(.red), try library.keyword("Rome")]), "c"),
        (.any([.label(.red), try library.keyword("Rome")]), "acfr"),
        (.all([try library.keyword("Italy"), .not(.collection(printed.id))]), "abf"),
        // Texts in the path that are looked for together: whole folders, filenames, and from
        // a folder into the filename. Two texts never find a photo with a half of each.
        (.any([try path("Trip/a"), try path("Day/f"), try path("/Gone/"), try path("b")]), "abfg"),
        (.any([try path("Trip/f"), try path("Day/a")]), ""),
        (.any([try path("Day/f"), try library.keyword("Family"), .kind(.video)]), "cfv"),
    ]
    for (rule, expected) in cases {
        #expect(try await library.items(library.create(rule)) == expected, "\(rule)")
        let others = "abcfgruv".filter { !expected.contains($0) }
        #expect(try await library.items(library.create(.not(rule))) == others, "not \(rule)")
    }
}

/// Rome is nested in Italy, but `a` was given only Rome.
@Test(arguments: CatalogKind.allCases)
func aPhotoHasAsManyKeywordsAsItWasGiven(kind: CatalogKind) async throws {
    let library = try Library(kind)
    let everything = "abcfgruv"
    let cases: [(NumberOfKeywords.Condition, String)] = [
        (.exactly(try number(0)), "gruv"), (.exactly(try number(1)), "abf"), (.exactly(try number(2)), "c"),
        (.exactly(try number(3)), ""),
        (.lessThan(try number(0)), ""), (.lessThan(try number(1)), "gruv"), (.lessThan(try number(2)), "abfgruv"),
        (.atMost(try number(0)), "gruv"), (.atMost(try number(1)), "abfgruv"), (.atMost(try number(2)), everything),
        (.atLeast(try number(0)), everything), (.atLeast(try number(1)), "abcf"), (.atLeast(try number(2)), "c"),
        (.moreThan(try number(0)), "abcf"), (.moreThan(try number(1)), "c"), (.moreThan(try number(9_999)), ""),
        (.between(try number(0), and: try number(1)), "abfgruv"), (.between(try number(2), and: try number(1)), "abcf"),
        (.between(try number(1), and: try number(1)), "abf"),
    ]
    for (condition, expected) in cases {
        let rule = CollectionRule.numberOfKeywords(condition)
        #expect(try await library.items(library.create(rule)) == expected, "\(condition)")
        let others = everything.filter { !expected.contains($0) }
        #expect(try await library.items(library.create(.not(rule))) == others, "not \(condition)")
        let count = try await library.catalog.matchCount(of: RuleTree(rule), editing: nil)
        #expect(count == RuleMatchCount(total: expected.count, unsupportedCount: expected.contains("u") ? 1 : 0))
    }
}

/// An unsupported file can have keywords from when it was a photo.
@Test(arguments: CatalogKind.allCases)
func zeroKeywordsAreNoKeywords(kind: CatalogKind) async throws {
    let library = try Library(kind)
    let none = try library.create(.noKeyword), zero = try library.create(.numberOfKeywords(.exactly(number(0))))
    let one = try library.create(.numberOfKeywords(.exactly(number(1))))
    #expect(try await library.items(zero) == "gruv")
    let photos = library.names.filter { "gr".contains($0.value) }.map(\.key).sorted()
    _ = try PhotoKeywords(catalog: library.catalog, writer: library.catalog)
        .add(typed: "Italy > Rome", to: library.catalog.mediaItems(ids: photos))
    let trip = try #require(try library.catalog.mediaItems(ids: photos).first { $0.displayName == "r" })
    try library.catalog.upsertMediaItems([MediaItemDraft(
        volumeID: 1, folderID: trip.folderID, kind: .unsupported, path: trip.path, metadata: .unsupported,
        fileSize: 1, modifiedAt: 1, dateAdded: 1)])
    #expect(try await library.items(none) == "uv")
    #expect(try await library.items(zero) == "uv")
    #expect(try await library.items(one) == "abfgr")
}

@Test(arguments: CatalogKind.allCases)
func aSmartCollectionFollowsTheCollectionsThatItUses(kind: CatalogKind) async throws {
    let library = try Library(kind)
    let base = try library.create(.label(.red))
    let left = try library.create(.any([.collection(base.id), .kind(.video)]))
    let right = try library.create(.not(.collection(base.id)))
    let both = try library.create(.all([.collection(left.id), .collection(right.id)]))
    let never = try library.create(.all([.collection(base.id), .not(.collection(base.id))]))
    #expect(try await library.items(both) == "v")
    #expect(try await library.items(never) == "")

    try library.catalog.setRules(RuleTree(try captured(nil, 250)), ofSmartCollection: base.id)
    #expect(try await library.items(left) == "arv")
    #expect(try await library.items(right) == "bcfgu")
    #expect(try await library.items(both) == "")
}

// MARK: - Text in the path

/// The filenames of the photos whose path has the text. "É" is one character here and an
/// "E" with an accent after it in the catalog.
@Test(arguments: CatalogKind.allCases, [
    // Whole folder names, at any depth and also at the start.
    ("/Winter/", "1 2 4"), ("//winter//", "1 2 4"), ("/Trips/WINTER/", "4"),
    // Also a part of a name, and the name of a file.
    ("Winter", "1 2 3 4 winter"), ("inter/", "1 2 4"), ("/Winter", "1 2 3 4 winter"), ("TER.jpg", "winter"),
    // From the folder into the filename.
    ("Winter/1", "1"), ("berg/3.JPG", "3"), ("/winter/day/2", "2"), ("/st", "start"), ("s/w", "4 winter"),
    ("Winter/2", ""), ("Winter/ay", ""), ("day/.jpg", ""), ("winter/inter", ""),
    // The root folder's own path doesn't count, and nothing comes after the filename.
    ("Nas", ""), ("Été", ""), ("Été/start", ""), ("start.jpg/", ""),
    (".jpg", "1 2 3 4 50%_a start winter"),
    // Accents count, but not how they are stored.
    ("/CAF\u{C9}/", "50%_a"), ("cafe\u{301}", "50%_a"), ("cafe", ""),
    // These have a meaning in SQL.
    ("%", "50%_a"), ("_", "50%_a"), ("é/50%_A", "50%_a"), ("Win%er", ""), ("W_nter", ""), ("*", ""), ("[a-z]", ""),
])
func aTextInThePathFindsItsPhotosAndNotFindsAllOthers(kind: CatalogKind, example: (typed: String, found: String)) async throws {
    let catalog = try #require(try kind.make() as? any Catalog)
    let root = try catalog.addRootFolder(AddRootFolderCommand(
        volumeIdentity: try #require(VolumeIdentity(networkServer: "nas.local", share: "photos")),
        rootPath: try RelativePath("Nas/E\u{301}te\u{301}"))).id
    var ids = ["": root]
    var names: [Int64: String] = [:]
    for (parent, folder, file) in [
        ("", "", "start.jpg"), ("", "/Winter", "1.jpg"), ("/Winter", "/Winter/Day", "2.jpg"),
        ("", "/Winterberg", "3.jpg"), ("", "/Trips", "winter.JPG"), ("/Trips", "/Trips/WINTER", "4.jpg"),
        ("", "/Cafe\u{301}", "50%_a.jpg"),
    ] {
        let path = "Nas/E\u{301}te\u{301}\(folder)"
        let id = try ids[folder] ?? catalog.seedFolder(parentID: ids[parent], path: path, indexState: .indexed).id
        ids[folder] = id
        try catalog.upsertMediaItems([MediaItemDraft(
            volumeID: 1, folderID: id, kind: .photo, path: RelativePath("\(path)/\(file)"),
            metadata: .photo(PhotoMetadata()), fileSize: 1, modifiedAt: 1, dateAdded: 1)])
        for item in try catalog.mediaItems(inFolder: id) { names[item.id] = String(item.displayName.dropLast(4)) }
    }
    #expect(names.count == 7)

    let rule = CollectionRule.pathContains(try #require(PathText(example.typed)))
    func items(_ rule: CollectionRule) async throws -> [String] {
        let name = try CollectionName("Some \(catalog.smartCollections().count)")
        let id = try catalog.createSmartCollection(named: name, rules: RuleTree(rule)).id
        return try await catalog.itemIDs(inSmartCollection: id).compactMap { names[$0] }.sorted()
    }
    let found = example.found.split(separator: " ").map(String.init)
    #expect(try await items(rule) == found)
    #expect(try await items(.not(rule)) == names.values.filter { !found.contains($0) }.sorted())
}

// MARK: - Something is gone

/// "Not Rome" would suddenly find everything if a deleted keyword just had no photos.
@Test(arguments: CatalogKind.allCases)
func aSmartCollectionSaysWhichKeywordIsGone(kind: CatalogKind) async throws {
    let library = try Library(kind)
    let rome = try #require(library.keywords["Rome"])
    let notRome = try library.create(.not(try library.keyword("Rome")), "Not Rome")
    let user = try library.create(.all([.kind(.photo), .collection(notRome.id)]), "Photos")
    let italy = try library.create(try library.keyword("Italy"), "Italy")
    #expect(try await library.items(user) == "bgr")

    let deletion = try library.catalog.deleteKeyword(rome)
    for collection in [notRome, user] {
        await #expect(throws: CatalogError.deletedTargets([.keyword(rome)], of: notRome.reference)) {
            _ = try await library.items(collection)
        }
    }
    // Nothing is wrong with a rule about the keyword that Rome was in.
    #expect(try await library.items(italy) == "b")

    _ = try library.catalog.undo(.keywords(deletion))
    #expect(try await library.items(user) == "bgr")
}

@Test(arguments: CatalogKind.allCases)
func aSmartCollectionThatIsGoneHasNoItems(kind: CatalogKind) async throws {
    let library = try Library(kind)
    await #expect(throws: CatalogError.smartCollectionNotFound(9)) {
        _ = try await library.catalog.itemIDs(inSmartCollection: 9)
    }
}

// MARK: - Counting before saving, features/collections/count-while-editing.feature

@Test(arguments: CatalogKind.allCases)
func rulesThatArentSavedAreCounted(kind: CatalogKind) async throws {
    let library = try Library(kind)
    let red = try library.create(.label(.red))
    let notRed = try library.create(.not(.collection(red.id)))
    let cases: [(CollectionRule, total: Int, unsupported: Int)] = [
        (.label(.red), 2, 0), (.label(.green), 0, 0),
        // `f` and `g` are missing, and `u` is neither a photo nor a video.
        (.kind(.photo), 6, 0), (.noKeyword, 4, 1), (.kind(.unsupported), 1, 1),
        (.collection(notRed.id), 6, 1), (.all([.collection(red.id), try library.keyword("Rome")]), 1, 0),
        // Used twice, so that a layer works it out.
        (.any([.all([.collection(notRed.id), .noKeyword]), .all([.collection(notRed.id), .label(nil)])]), 6, 1),
    ]
    for (rule, total, unsupported) in cases {
        let count = try await library.catalog.matchCount(of: RuleTree(rule), editing: nil)
        #expect(count == RuleMatchCount(total: total, unsupportedCount: unsupported), "\(rule)")
    }
    // The one that is edited has other rules in the catalog.
    #expect(try await library.catalog.matchCount(of: RuleTree(.kind(.video)), editing: red.id).total == 1)
    #expect(try library.catalog.smartCollections().count == 2, "nothing is saved")
}

/// A number would be wrong: "not Rome" would count everything.
@Test(arguments: CatalogKind.allCases)
func whatCantBeSavedOrOpenedIsntCounted(kind: CatalogKind) async throws {
    let library = try Library(kind)
    let rome = try #require(library.keywords["Rome"])
    let notRome = try library.create(.not(try library.keyword("Rome")), "Not Rome")
    let photos = try library.create(.all([.kind(.photo), .collection(notRome.id)]), "Photos")
    func expect(_ rule: CollectionRule, editing id: Int64? = nil, throws error: CatalogError) async {
        await #expect(throws: error) { _ = try await library.catalog.matchCount(of: RuleTree(rule), editing: id) }
    }
    await expect(.not(.collection(99)), throws: .smartCollectionNotFound(99))
    await expect(.not(.folder(99, includesSubfolders: true)), throws: .folderNotFound(99))
    // It would use the rules that it has now.
    await expect(
        .not(.collection(photos.id)), editing: notRome.id,
        throws: .smartCollectionLoop([notRome.reference, photos.reference]))
    #expect(try await library.catalog.matchCount(of: RuleTree(.collection(photos.id)), editing: nil).total == 3)

    _ = try library.catalog.deleteKeyword(rome)
    await expect(.not(.keyword(rome, includesNested: true)), throws: .keywordNotFound(rome))
    await expect(.collection(photos.id), throws: .deletedTargets([.keyword(rome)], of: notRome.reference))
}

// MARK: - The number in the sidebar, features/collections/collection-counts.feature

@Test(arguments: CatalogKind.allCases)
func aSmartCollectionCountsThePhotosAndVideosThatAreThere(kind: CatalogKind) async throws {
    let library = try Library(kind)
    let count = CountPhotosOfCollections(catalog: library.catalog)
    let red = try library.create(.label(.red))
    let notRed = try library.create(.not(.collection(red.id)))
    // `f` and `g` are missing, and `u` is neither a photo nor a video.
    let cases: [(CollectionRule, Int)] = [
        (.label(.red), 2), (.label(.green), 0), (.label(nil), 2), (.kind(.photo), 4), (.kind(.unsupported), 0),
        (try library.keyword("Rome"), 2), (.collection(notRed.id), 3),
        // Used twice, so that a layer works it out.
        (.any([.all([.collection(notRed.id), .kind(.photo)]), .all([.collection(notRed.id), .label(.blue)])]), 3),
    ]
    for (rule, number) in cases {
        let collection = try library.create(rule)
        #expect(try await count.execute(collection.id).photoCount == number, "\(rule)")
        // The same if it is open.
        let shown = try await library.catalog.itemIDs(inSmartCollection: collection.id)
        #expect(try await count.execute(shown: shown) == number, "\(rule)")
    }
}

@Test(arguments: CatalogKind.allCases)
func aNumberSaysWhatItFollowsFrom(kind: CatalogKind) async throws {
    let library = try Library(kind)
    let count = CountPhotosOfCollections(catalog: library.catalog)
    let italy = try library.create(try library.keyword("Italy"))
    let user = try library.create(.all([.kind(.photo), .not(.collection(italy.id))]))
    let other = try library.create(.label(.red))
    let named = try ["Italy", "Rome"].map { try #require(library.keywords[$0]) }
    #expect(try await count.execute(user.id).basis == CollectionCountBasis(
        rules: [italy.id: italy.rules, user.id: user.rules], keywordIDs: Set(named)))
    #expect(try await count.execute(other.id).basis == CollectionCountBasis(
        rules: [other.id: other.rules], keywordIDs: []))
}

/// "Not Rome" would count everything.
@Test(arguments: CatalogKind.allCases)
func aSmartCollectionWhoseKeywordIsGoneHasNoNumber(kind: CatalogKind) async throws {
    let library = try Library(kind)
    let rome = try #require(library.keywords["Rome"])
    let notRome = try library.create(.not(try library.keyword("Rome")), "Not Rome")
    let user = try library.create(.collection(notRome.id), "User")
    _ = try library.catalog.deleteKeyword(rome)
    await #expect(throws: CatalogError.deletedTargets([.keyword(rome)], of: notRome.reference)) {
        _ = try await library.catalog.photoCount(inSmartCollection: user.id)
    }
    await #expect(throws: CatalogError.smartCollectionNotFound(99)) {
        _ = try await library.catalog.photoCount(inSmartCollection: 99)
    }
}

// MARK: - Limits

/// The most that is allowed finds its photos, and one more is refused, also before it is saved.
private func expectLimit(_ library: Library, _ most: SmartCollection, _ tooMany: SmartCollection) async throws {
    #expect(try await library.items(most) == "cr")
    #expect(try await library.catalog.matchCount(of: most.rules, editing: most.id).total == 2)
    await #expect(throws: CatalogError.smartCollectionTooLarge(nil)) {
        _ = try await library.catalog.matchCount(of: tooMany.rules, editing: tooMany.id)
    }
    await #expect(throws: CatalogError.smartCollectionTooLarge(tooMany.reference)) {
        _ = try await library.items(tooMany)
    }
}

@Test(arguments: CatalogKind.allCases)
func aSmartCollectionNeedsOnlySoManyCollections(kind: CatalogKind) async throws {
    let library = try Library(kind)
    var most = try library.create(.label(.red))
    // Each is used only once, so the limit of layers doesn't count here.
    for _ in 2...CatalogDatabase.maxNeededCollections { most = try library.create(.collection(most.id)) }
    try await expectLimit(library, most, library.create(.collection(most.id), "Too many"))
}

@Test(arguments: CatalogKind.allCases)
func aSmartCollectionNeedsOnlySoManyRules(kind: CatalogKind) async throws {
    let library = try Library(kind)
    /// A group with this many rules. The group itself is one of them.
    func used(_ ruleCount: Int) throws -> CollectionRule {
        .collection(try library.create(.any(Array(repeating: .label(.red), count: ruleCount - 1))).id)
    }
    let count = CatalogDatabase.maxNeededRules / RuleTree.maxRuleCount
    // The last one leaves room for the rules that name them all, and the group of those.
    let all = try (1..<count).map { _ in try used(RuleTree.maxRuleCount) } + [used(RuleTree.maxRuleCount - count - 1)]
    let most = try library.create(.any(all))
    #expect(most.rules.ruleCount == count + 1)
    try await expectLimit(library, most, library.create(.any(all + [.label(.red)]), "Too many"))
}

@Test(arguments: CatalogKind.allCases)
func aSmartCollectionNeedsOnlySoManySharedCollectionsInARow(kind: CatalogKind) async throws {
    let library = try Library(kind)
    func usingTwice(_ used: SmartCollection, _ name: String? = nil) throws -> SmartCollection {
        try library.create(
            .any([.all([.collection(used.id), .kind(.photo)]), .all([.collection(used.id), .noKeyword])]), name)
    }
    var most = try library.create(.label(.red))
    for _ in 1...CatalogDatabase.maxLayers { most = try usingTwice(most) }
    try await expectLimit(library, most, usingTwice(most, "Too many"))

    // Beside each other, there can be more of them.
    let beside = try (0...CatalogDatabase.maxLayers).map { _ in
        CollectionRule.collection(try library.create(.label(.red)).id)
    }
    #expect(try await library.items(library.create(.any(beside + beside))) == "cr")
}

// MARK: - Random rules

/// A random library, and the smart collections that it should have.
private struct RandomLibrary {
    let catalog: CatalogDatabase
    var random: SplitMix64
    let folderIDs: [Int64]
    var keywordIDs: [Int64] = []
    var collections: [Int64: SmartCollection] = [:]
    var collectionIDs: [Int64] { collections.keys.sorted() }
    /// From the volume to the filename.
    private var itemPaths: [String] = []

    @discardableResult
    mutating func create(_ name: String, _ rules: RuleTree) throws -> Int64 {
        let name = try CollectionName(name)
        let created = try catalog.createSmartCollection(named: name, rules: rules)
        #expect(created == SmartCollection(id: created.id, folderID: nil, name: name, rules: rules))
        #expect(collections.updateValue(created, forKey: created.id) == nil)
        return created.id
    }

    /// Changes the rules, unless a collection would use itself then. Returns whether it did.
    mutating func setRules(_ rules: RuleTree, of id: Int64) throws -> Bool {
        let before = try #require(collections[id])
        let loop = CollectionUses(collections.mapValues(\.rules.usedCollectionIDs))
            .loop(from: id, using: rules.usedCollectionIDs)
        let refusal = try loop.map { CatalogError.smartCollectionLoop(try $0.map { try #require(collections[$0]).reference }) }
        #expect(try refused { try catalog.setRules(rules, ofSmartCollection: id) } == refusal)
        guard refusal == nil else { return false }
        collections[id] = SmartCollection(id: id, folderID: before.folderID, name: before.name, rules: rules)
        return true
    }

    /// Deletes a collection, unless others use it. Returns whether it did.
    mutating func delete(_ id: Int64) throws -> Bool {
        let users = collections.values.filter { $0.rules.usedCollectionIDs.contains(id) }.map(\.reference)
        let refusal = users.isEmpty ? nil : CatalogError.smartCollectionInUse(by: users.sorted { $0.id < $1.id })
        #expect(try refused { try catalog.deleteSmartCollection(id) } == refusal)
        guard refusal == nil else { return false }
        collections[id] = nil
        return true
    }

    func deleteKeyword(_ id: Int64) throws {
        let whole = try WholeCatalog(catalog)
        let inside = whole.keywords.keys.filter { whole.isKeyword($0, in: id) }
        #expect(try catalog.deleteKeyword(id).deletedKeywords.count == inside.count)
    }

    private func refused(_ change: () throws -> Void) throws -> CatalogError? {
        do {
            try change()
            return nil
        } catch let error as CatalogError {
            return error
        }
    }

    init(seed: UInt64) throws {
        catalog = try CatalogDatabase(path: ":memory:")
        random = SplitMix64(seed: seed)
        let identity = try #require(VolumeIdentity(networkServer: "nas.local", share: "photos"))
        var folders: [(id: Int64, path: String)] = [(1, "Nas/Été")]
        _ = try catalog.addRootFolder(
            AddRootFolderCommand(volumeIdentity: identity, rootPath: RelativePath(folders[0].path)))
        for number in 1...4 {
            let parent = folders.randomElement(using: &random) ?? folders[0]
            let path = "\(parent.path)/\(Self.name(number, &random))"
            let id = try catalog.seedFolder(parentID: parent.id, path: path, indexState: .indexed).id
            folders.append((id, path))
        }
        folderIDs = folders.map(\.id)

        var unsupported: [MediaItemDraft] = []
        for number in 1...25 {
            let folder = folders.randomElement(using: &random) ?? folders[0]
            let date = Int.random(in: 0..<3, using: &random) == 0 ? nil : Int64.random(in: 0..<10, using: &random)
            let metadata: TechnicalMetadata = switch Int.random(in: 0..<6, using: &random) {
            case 0: .unsupported
            case 1, 2: .video(try VideoMetadata(captureDate: date))
            default: .photo(try PhotoMetadata(captureDate: date))
            }
            let path = "\(folder.path)/\(Self.name(number, &random)).JPG"
            itemPaths.append(path)
            func draft(_ metadata: TechnicalMetadata) throws -> MediaItemDraft {
                try MediaItemDraft(
                    volumeID: 1, folderID: folder.id, kind: metadata.kind, path: RelativePath(path),
                    metadata: metadata, fileSize: 1, modifiedAt: 1, dateAdded: 1)
            }
            if metadata == .unsupported { unsupported.append(try draft(metadata)) }
            // An unsupported file only has keywords from when it was a photo.
            let first = try draft(metadata == .unsupported ? .photo(PhotoMetadata()) : metadata)
            try catalog.upsertMediaItems([first])
            let id = Int64(number)
            if Bool.random(using: &random) {
                let label = Label.allCases.prefix(3).randomElement(using: &random)
                _ = try catalog.setMediaItemColorLabels(ids: [id], label: label)
            }
            let ratings: [Rating] = [.rejected, .stars(.one), .unrated, .unrated, .stars(.five)]
            _ = try catalog.setMediaItemRatings(catalog.mediaItems(ids: [id]), rating: ratings[number % 5])
            for _ in 0..<Int.random(in: 0...2, using: &random) {
                // Names nest three deep: "1", "1 > 2", "1 > 2 > 3".
                let typed = try (0...Int.random(in: 0...2, using: &random))
                    .map { _ in try KeywordName("\(Int.random(in: 1...3, using: &random))") }
                let path = KeywordPath(typed[0], Array(typed.dropFirst()))
                _ = try catalog.addKeywords([.new(path, inside: nil)], to: catalog.mediaItems(ids: [id]))
            }
        }
        try catalog.upsertMediaItems(unsupported)
        try catalog.markMediaItemsMissing(ids: [3, 7])
        keywordIDs = try catalog.keywordTree().keywords.map(\.id).sorted()
    }

    /// A name for a file or folder. The number makes it unique. Half of the names have their
    /// accents apart from the letters.
    private static func name(_ number: Int, _ random: inout SplitMix64) -> String {
        let words = ["Winter", "WINTER", "Été", "ete", "50%", "a_b", "Ça", "日本", "👩‍👧 "]
        let name = "\(words.randomElement(using: &random) ?? "")\(number)"
        return Bool.random(using: &random) ? name.decomposedStringWithCanonicalMapping : name
    }

    /// A piece of the path of an item, in another case or with its accents stored in another
    /// way. Some pieces reach into the path of the root folder, which doesn't count.
    mutating func pathText() -> PathText? {
        let path = Array("/\(itemPaths.randomElement(using: &random) ?? "")".precomposedStringWithCanonicalMapping)
        let start = Int.random(in: path.indices, using: &random)
        var typed = String(path[start...].prefix(Int.random(in: 1...8, using: &random)))
        switch Int.random(in: 0..<3, using: &random) {
        case 0: typed = typed.uppercased()
        case 1: typed = typed.lowercased()
        default: break
        }
        return PathText(Bool.random(using: &random) ? typed.decomposedStringWithCanonicalMapping : typed)
    }

    mutating func rule(depth: Int = 1) throws -> CollectionRule {
        func some(_ ids: [Int64]) -> Int64? { ids.randomElement(using: &random) }
        switch Int.random(in: 0..<(depth < 5 ? 15 : 10), using: &random) {
        case 0: return .label(Bool.random(using: &random) ? nil : Label.allCases.prefix(3).randomElement(using: &random))
        case 1: return .kind(MediaKind.allCases.randomElement(using: &random) ?? .photo)
        case 2:
            let ends = [nil, Int64.random(in: 0..<10, using: &random), Int64.random(in: 0..<10, using: &random)]
            guard let range = CaptureDateRange(
                from: ends.randomElement(using: &random) ?? nil, before: ends.randomElement(using: &random) ?? nil
            ) else { return .noKeyword }
            return .captured(range)
        case 3: return .folder(some(folderIDs) ?? 1, includesSubfolders: .random(using: &random))
        case 4, 5:
            guard let id = some(keywordIDs) else { return .noKeyword }
            return .keyword(id, includesNested: .random(using: &random))
        case 6, 7: return some(collectionIDs).map { .collection($0) } ?? .noKeyword
        case 8: return pathText().map { .pathContains($0) } ?? .noKeyword
        case 9:
            return switch Int.random(in: 0..<4, using: &random) {
            case 0: .rejected
            case 1: .stars(atLeast: Rating.Stars.allCases.randomElement(using: &random) ?? .one)
            default: .numberOfKeywords(try condition())
            }
        case 10, 11: return .not(try rule(depth: depth + 1))
        case let choice:
            var rules: [CollectionRule] = []
            for _ in 0..<Int.random(in: 1...4, using: &random) { rules.append(try rule(depth: depth + 1)) }
            return choice == 12 ? .all(rules) : .any(rules)
        }
    }

    /// A photo here has at most four keywords.
    private mutating func condition() throws -> NumberOfKeywords.Condition {
        let one = try number(.random(in: 0...4, using: &random)), other = try number(.random(in: 0...4, using: &random))
        let all: [NumberOfKeywords.Condition] = [
            .exactly(one), .lessThan(one), .atMost(one), .atLeast(one), .moreThan(one), .between(one, and: other),
        ]
        return all.randomElement(using: &random) ?? all[0]
    }

    /// What is in each collection, or why nobody can tell, as asking every rule says too.
    func compareItems() async throws -> [Result<Set<Int64>, CatalogError>] {
        let whole = try WholeCatalog(catalog)
        var results: [Result<Set<Int64>, CatalogError>] = []
        for id in collectionIDs {
            let collection = try #require(collections[id])
            #expect(try catalog.smartCollection(id: id) == collection)
            let expected: Result<Set<Int64>, CatalogError>, found: Result<Set<Int64>, CatalogError>
            do {
                expected = .success(Set(try whole.items(in: id, of: collections).map(\.id)))
            } catch let error as CatalogError {
                expected = .failure(error)
            }
            do {
                let ids = try await catalog.itemIDs(inSmartCollection: id)
                #expect(Set(ids).count == ids.count)
                #expect(try await catalog.matchCount(of: collection.rules, editing: id).total == ids.count)
                found = .success(Set(ids))
            } catch let error as CatalogError {
                found = .failure(error)
            }
            #expect(found == expected, "\(collection.rules.root)")
            results.append(found)
        }
        return results
    }
}

/// More texts than among the random rules, and with a count of those that matter.
@Test func randomTextsInThePathFindTheSameItemsAsSearchingEachPath() async throws {
    var some = 0, intoFilename = 0, none = 0, someOfGroup = 0
    for seed in 0..<40 as Range<UInt64> {
        var library = try RandomLibrary(seed: seed)
        var texts: [PathText] = []
        for _ in 0..<30 {
            guard let text = library.pathText() else { continue }
            try library.create("Some \(library.collections.count)", RuleTree(.pathContains(text)))
            texts.append(text)
        }
        // The texts of a group are looked for together.
        for start in stride(from: 0, to: texts.count - 3, by: 3) {
            let group = CollectionRule.any(texts[start..<start + 3].map { .pathContains($0) })
            try library.create("Some \(library.collections.count)", RuleTree(group))
        }
        let results = try await library.compareItems()
        for result in results.dropFirst(texts.count) where try (1..<25).contains(result.get().count) { someOfGroup += 1 }
        for (text, result) in zip(texts, results) {
            let count = try result.get().count
            if count == 0 { none += 1 }
            if count > 0, count < 25 {
                some += 1
                if text.text.dropFirst().dropLast().contains("/") { intoFilename += 1 }
            }
        }
    }
    #expect(
        some > 500 && intoFilename > 100 && none > 50 && someOfGroup > 100,
        "\(some), \(intoFilename), \(none), \(someOfGroup)")
}

@Test func randomRulesFindTheSameItemsAsAskingEachRuleAboutEachItem() async throws {
    var some = 0, loops = 0, gone = 0, inUse = 0
    for seed in 0..<250 as Range<UInt64> {
        var library = try RandomLibrary(seed: seed)
        for number in 1...7 {
            try library.create("\(number)", RuleTree(library.rule()))
        }
        // Now an older one can also use a newer one, which can make a loop.
        for _ in 0..<5 {
            let id = try #require(library.collectionIDs.randomElement(using: &library.random))
            if try !library.setRules(RuleTree(library.rule()), of: id) { loops += 1 }
        }
        for case .success(let ids) in try await library.compareItems() where !ids.isEmpty && ids.count < 25 { some += 1 }

        let deleted = try #require(library.collectionIDs.randomElement(using: &library.random))
        if try !library.delete(deleted) { inUse += 1 }
        if let keyword = library.keywordIDs.randomElement(using: &library.random) {
            try library.deleteKeyword(keyword)
        }
        for case .failure in try await library.compareItems() { gone += 1 }
        #expect(try library.catalog.read { try Row.fetchAll($0, sql: "PRAGMA foreign_key_check").isEmpty })
    }
    // Otherwise it would compare hardly anything.
    #expect(some > 500 && loops > 50 && gone > 50 && inUse > 30, "\(some), \(loops), \(gone), \(inUse)")
}

@Test(arguments: CatalogKind.allCases, [false, true])
func aSavedFilterFindsWhatTheFilterShows(kind: CatalogKind, includesSubfolders: Bool) async throws {
    let library = try Library(kind)
    let catalog = library.catalog
    let ids = try ["Italy", "Rome", "Family"].map { try #require(library.keywords[$0]) }
    let population = Population(folderID: library.trip, includesSubfolders: includesSubfolders)
    // Red alone would also find the photo in the folder above.
    let cases: [(MediaFilter, String)] = [
        (MediaFilter(keywordIDs: [ids[0]]), includesSubfolders ? "abcf" : "abc"),
        (MediaFilter(keywordIDs: [ids[1], ids[2]]), "c"),
        (MediaFilter(labels: [.red]), "c"),
        (MediaFilter(labels: [.red, .blue]), "cv"),
        (MediaFilter(labels: [nil, .blue]), includesSubfolders ? "abfguv" : "abuv"),
        (MediaFilter(keywordIDs: [ids[0]], labels: [nil]), includesSubfolders ? "abf" : "ab"),
    ]
    for (number, (filter, expected)) in cases.enumerated() {
        let saved = try SmartCollections(catalog: catalog, writer: catalog)
            .save(RuleTree(filter, in: population), as: CollectionName("Filter \(number)"))
        #expect(try await library.items(saved) == expected, "\(filter)")
        #expect(try await catalog.itemIDs(matching: filter, in: population)
            == Set(catalog.itemIDs(inSmartCollection: saved.id)), "\(filter)")
    }
}

// MARK: - Which numbers a change can matter to

/// Whatever the user does to labels, ratings and keywords, a number that chidori doesn't count again is
/// still right. That goes for each kind of change, and for undoing and redoing it.
@Test func aNumberThatIsntCountedAgainStaysRight() async throws {
    /// How often a number changed, and how often one didn't have to be counted.
    var changed = 0, spared = 0
    for seed in 0..<40 as Range<UInt64> {
        var library = try RandomLibrary(seed: seed)
        for number in 1...7 {
            // Half of them ask only for one thing, so that a change can be about something else.
            try library.create("\(number)", RuleTree(library.rule(depth: number.isMultiple(of: 2) ? 5 : 1)))
        }
        var annotations = RandomAnnotations(library.catalog)
        var before = try await library.photoCounts()
        for _ in 0..<12 {
            let changes = try await annotations.changeSomething(using: &library.random)
            let after = try await library.photoCounts()
            for id in library.collectionIDs {
                // Nil if one of its keywords is gone.
                let mayChange = before[id].map { $0.basis.mayChange(after: changes) } ?? true
                if before[id]?.photoCount != after[id]?.photoCount {
                    changed += 1
                    let rules = try #require(library.collections[id]).rules.root
                    #expect(mayChange, "\(rules) after \(changes)")
                }
                if !mayChange {
                    spared += 1
                    #expect(before[id]?.basis == after[id]?.basis)
                }
            }
            before = after
        }
    }
    #expect(changed > 100 && spared > 1_000, "\(changed), \(spared)")
}

private extension RandomLibrary {
    /// The numbers by the ID of the collection, without those that nobody can tell.
    func photoCounts() async throws -> [Int64: CollectionPhotoCount] {
        let whole = try WholeCatalog(catalog)
        var counts: [Int64: CollectionPhotoCount] = [:]
        for id in collectionIDs {
            counts[id] = try? await catalog.photoCount(inSmartCollection: id)
            #expect(try counts[id] == (try? whole.photoCount(in: id, of: collections)))
        }
        return counts
    }
}

/// Changes the labels, ratings and keywords of a catalog with 25 items at random. What each change
/// did and said is compared with all that was there before it and is there after it.
private struct RandomAnnotations {
    /// Everything that the user gave the items, and all keywords.
    private struct Given: Equatable {
        var labels: [Int64: Label]
        var ratings: [Int64: Rating]
        var keywords: [Int64: Set<Int64>]
        let tree: [Int64: Keyword]

        init(_ catalog: CatalogDatabase) throws {
            let whole = try WholeCatalog(catalog)
            labels = whole.items.compactMapValues(\.colorLabel)
            ratings = whole.items.mapValues(\.rating)
            keywords = whole.itemKeywords
            tree = whole.keywords
        }
    }

    private let catalog: CatalogDatabase
    private let undoable: UndoableChanges
    /// What undoing and redoing have to bring back, the next one last.
    private var toUndo: [Given] = [], toRedo: [Given] = []

    init(_ catalog: CatalogDatabase) {
        self.catalog = catalog
        undoable = UndoableChanges(keywords: catalog, writer: catalog, eventLog: nil, newlyAnnotated: { _ in })
    }

    /// Some changes do nothing, such as undoing without a change before.
    mutating func changeSomething(using random: inout SplitMix64) async throws -> ChangedAnnotations {
        let kind = Int.random(in: 0..<9, using: &random)
        let photoIDs = (0..<Int.random(in: 1...4, using: &random)).map { _ in Int64.random(in: 1...25, using: &random) }
        let shown = try catalog.mediaItems(ids: Array(Set(photoIDs)).sorted())
        let keywords = try catalog.keywordTree().keywords.map(\.id).sorted()
        let keyword = keywords.randomElement(using: &random) ?? 1
        let place = Bool.random(using: &random) ? nil : keywords.randomElement(using: &random)
        let label = Bool.random(using: &random) ? nil : Label.allCases.prefix(3).randomElement(using: &random)
        let rating = [Rating.unrated, .rejected, .stars(.one), .stars(.three), .stars(.five)]
            .randomElement(using: &random) ?? .unrated
        let new = KeywordPath(try KeywordName("\(Int.random(in: 1...6, using: &random))"))
        let before = try Given(catalog)
        // Some are refused, such as a keyword inside itself.
        _ = try? await undoable.make(after: 0) { changes in
            switch kind {
            case 0: _ = try changes.setColorLabels(shown, label: label)
            case 1: _ = try changes.setRatings(shown, rating: rating)
            case 2: _ = try changes.addKeywords([.existing(keyword)], to: shown)
            case 3: _ = try changes.addKeywords([.new(new, inside: place)], to: shown)
            case 4: _ = try changes.removeKeyword(keyword, from: shown)
            case 5: _ = try changes.moveKeyword(keyword, into: place)
            case 6: _ = try changes.deleteKeyword(keyword)
            case 7: _ = try changes.undo()
            default: _ = try changes.redo()
            }
        }
        let after = try Given(catalog)

        // `KeywordMoveContractTests` works out by itself what the changes of keywords do.
        var expected = before
        switch kind {
        case 0: for item in shown { expected.labels[item.id] = label }
        // An unsupported file can still lose the rating that it got as a photo.
        case 1:
            for item in shown where item.kind != .unsupported || rating == .unrated {
                expected.ratings[item.id] = rating
            }
        case 7: expected = toUndo.popLast() ?? before
        case 8: expected = toRedo.popLast() ?? before
        default: expected = after
        }
        #expect(after == expected, "\(kind)")
        if after != before {
            switch kind {
            case 7: toRedo.append(before)
            case 8: toUndo.append(before)
            default: (toUndo, toRedo) = (toUndo + [before], [])
            }
        }
        let changes = await undoable.takeChanged()
        expectReported(changes, from: before, to: after)
        return changes
    }

    private func expectReported(_ changes: ChangedAnnotations, from before: Given, to after: Given) {
        var labels: Set<Label?> = [], ratings: Set<Rating> = [], keywordIDs: Set<Int64> = []
        for id in Int64(1)...25 {
            if before.labels[id] != after.labels[id] { labels.formUnion([before.labels[id], after.labels[id]]) }
            if before.ratings[id] != after.ratings[id] {
                ratings.formUnion([before.ratings[id] ?? .unrated, after.ratings[id] ?? .unrated])
            }
            keywordIDs.formUnion((before.keywords[id] ?? []).symmetricDifference(after.keywords[id] ?? []))
        }
        #expect(changes.labels == labels)
        #expect(changes.ratings == ratings)
        #expect(changes.keywordIDs == keywordIDs)
        #expect(changes.changesKeywordTree == (before.tree != after.tree))
    }
}
