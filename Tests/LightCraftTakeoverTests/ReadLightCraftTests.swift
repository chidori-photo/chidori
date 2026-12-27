// Covers no feature file: the takeover from LightCraft isn't part of the app (#470).
import ChidoriDomain
import Foundation
import Testing
@testable import LightCraftTakeover

private let photos = "/tmp/lightcraft-example/Photos/"

private func photo(
    _ id: UInt64, _ path: String, size: UInt64, _ width: UInt32, _ height: UInt32, second: Int, keywords: [[String]] = [],
    rating: UInt8 = 0, label: Label? = nil, flag: LightCraftPhoto.Flag = .none, isDeleted: Bool = false, isBrowsed: Bool = false,
    copyOf: UInt64? = nil
) -> LightCraftPhoto {
    LightCraftPhoto(
        id: id, path: path, fileSize: size, width: width, height: height, captured: "2019-07-14T19:21:0\(second)",
        keywords: keywords, storedKeywords: keywords.map { $0.joined(separator: "|") }, rating: rating, label: label, flag: flag,
        isDeleted: isDeleted, isBrowsed: isBrowsed, copyOf: copyOf, imported: secondsOfCapture("2026-12-27T12:20:46"))
}

@Test func allPhotosAreRead() throws {
    // In a constant of its own, because its folder is removed as soon as nobody has it anymore.
    let test = try TestLibrary(.snapshot)
    let library = try test.read()
    let forum = [["Places", "Italy", "Rome", "Forum"], ["Family"]]
    let expected = [
        photo(1, photos + "2019/Rome/arch.png", size: 2882, 40, 30, second: 1, keywords: forum, label: .red),
        photo(2, photos + "2019/Rome/caf\u{E9}.png", size: 2926, 30, 40, second: 2,
              keywords: [["places", "italy", "ROME"], ["Caf\u{E9}"]]),
        photo(3, photos + "2019/tower.png", size: 2427, 32, 32, second: 3,
              keywords: [["Cafe\u{301}"], ["Family", "Rome"]], flag: .reject),
        photo(4, photos + "2020/dog.png", size: 1518, 20, 30, second: 4,
              keywords: [["Say \"cheese\" \\ smile"]], label: .purple, flag: .pick),
        photo(5, photos + "2020/harbor.png", size: 3744, 48, 32, second: 5, isDeleted: true),
        photo(6, photos + "2019/Rome/arch.png", size: 2882, 40, 30, second: 1, keywords: forum, label: .red, copyOf: 1),
        photo(7, "/tmp/lightcraft-example/Browsed/plain.png", size: 1424, 24, 24, second: 6, isBrowsed: true),
    ]
    let found = try withExtendedLifetime(test) { try library.photos }
    #expect(found == expected)
    #expect(found.map { $0.keywords.map(scalars) } == expected.map { $0.keywords.map(scalars) })
    #expect(library.photoCount == 7)
}

@Test func theKeywordTreeHasParentsAndKeywordsWithoutPhotos() throws {
    let keywords = try TestLibrary(.snapshot).read().keywords
    // First the list, by name, then what the photos add. "places|italy|ROME" is in the tree
    // already, and the two ways of storing "Café" are two keywords in LightCraft.
    #expect(keywords.map { scalars($0.path) } == [
        ["Archive"],
        ["Places"], ["Places", "France"], ["Places", "France", "Paris"],
        ["Places", "Italy"], ["Places", "Italy", "Rome"], ["Places", "Italy", "Rome", "Forum"],
        ["Family"], ["Caf\u{E9}"], ["Cafe\u{301}"], ["Family", "Rome"], ["Say \"cheese\" \\ smile"],
    ].map(scalars))
    #expect(keywords.filter { $0.synonymCount > 0 }.map(\.path) == [["Places", "France", "Paris"]])
    #expect(keywords.map(\.synonymCount).reduce(0, +) == 2)
    #expect(keywords.filter(\.hasExportOptions).map(\.path) == [["Archive"]])
}

@Test func labelNamesAndAlbumsAreRead() throws {
    let library = try TestLibrary(.snapshot).read()
    #expect(library.labelNames == [.red: "To print", .blue: "Send to Anna"])

    let albums = library.albums
    try #require(albums.map(\.id) == [1, 2, 3, 4, 5, 6])
    #expect(albums.map(\.name) == ["Projects", "2019", "Best of Rome", "Rejected or red", "In Italy", "Drafts"])
    #expect(albums.map(\.parentID) == [nil, 1, 2, 1, nil, nil])
    #expect(albums.map(\.isFolder) == [true, true, false, false, false, false])
    #expect(albums.map(\.photoCount) == [0, 0, 2, 0, 0, 0])
    #expect(albums.map(\.hasCover) == [false, false, true, false, false, false])
    #expect(albums.map(\.isOrderedByHand) == [true, false, false, false, true, true])
    #expect(albums.map { $0.rules != nil } == [false, false, false, true, true, false])

    // The rules are handed on as they are.
    let red = try #require(albums[3].rules.map { try JSONSerialization.jsonObject(with: $0) } as? [String: Any])
    #expect(red["ruleSet"] as? NSDictionary == [
        "match": "any",
        "rules": [
            ["field": "flag", "op": "is", "value": "reject"],
            ["field": "label", "op": "is", "value": "red"],
            ["group": ["match": "none", "rules": [["field": "keywords", "op": "contains", "value": "Rome"]]]],
        ],
    ] as NSDictionary)
    let italy = try #require(albums[4].rules.map { try JSONSerialization.jsonObject(with: $0) } as? [String: Any])
    #expect(italy["keyword"] as? String == "Places|Italy")
    #expect(italy["labels"] as? [String] == ["red", "blue"])
}

@Test(arguments: ExampleLibrary.allCases)
func readingChangesNothingInTheLibrary(_ example: ExampleLibrary) throws {
    let test = try TestLibrary(example)
    let before = try test.state()
    try #require(before.count >= 6)
    _ = try test.read().photos
    #expect(try test.state() == before)

    // Nor does a refusal, which also leaves no copy.
    let refused = try TestLibrary(example)
    try refused.replace("\"next_album\"", with: "\"last_album\"")
    let damaged = try refused.state()
    #expect(throws: LibraryRefusal.unknownKey(file: "catalog.snap", "last_album")) { try refused.read() }
    #expect(try refused.state() == damaged)
    #expect(!FileManager.default.fileExists(atPath: refused.copy.path))
}

@Test func labelsOfFoldersAreRead() throws {
    // As LightCraft itself wrote it into its log.
    #expect(try TestLibrary(.log).read().labeledFolders == [.init(path: "/Volumes/photos/library/2001", label: .green)])

    let test = try TestLibrary(.snapshot)
    try test.change("catalog.snap") { root in
        try member(["catalog"], of: root)["folder_records"] = [
            "/a": ["label": "red"], "/a/b": ["made": "/a/B"], "/c": ["label": "blue", "made": "/c"], "/d": ["label": "yellow"],
            "/e": ["label": "green"],
        ]
    }
    try test.writeLog([
        // The snapshot has paths as LightCraft compares them, the log as they were typed.
        #"{"op":"setFolderRecord","folder":"//server/a","record":{"label":"green"}}"#,
        #"{"op":"setFolderRecord","folder":"/a/x/..//./","record":{"label":"purple"}}"#,
        #"{"op":"setFolderRecord","folder":"/c","record":null}"#, #"{"op":"setFolderRecord","folder":"/d","record":{}}"#,
        #"{"op":"setFolderRecord","folder":"\\\\f\\g","record":{"label":"red"}}"#,
        #"{"op":"setFolderRecord","folder":"/f\\g","record":{"label":"blue"}}"#,
    ])
    #expect(try test.read().labeledFolders == [
        .init(path: "//f/g", label: .red), .init(path: "//server/a", label: .green), .init(path: "/a", label: .purple),
        .init(path: "/e", label: .green), .init(path: "/f/g", label: .blue),
    ])
}

/// Nothing takes stars over, so the report has to say how many photos have some.
@Test func starsAreRead() throws {
    let test = try TestLibrary(.snapshot)
    try test.changeSegment { try member(["photos", "4"], of: $0)["rating"] = 3 }
    #expect(try test.read().photos.map(\.rating) == [0, 0, 0, 3, 0, 0, 0])
}

/// LightCraft can go on with its work as soon as the files are cloned.
@Test(arguments: ExampleLibrary.allCases)
func thePhotosAreReadFromTheClone(_ example: ExampleLibrary) throws {
    let test = try TestLibrary(example)
    let library = try test.read()
    try FileManager.default.removeItem(at: test.library)
    #expect(try withExtendedLifetime(test) { try library.photos.count } == example.expected.photos.count)
}

@Test func damagedLogsBesideTheLibraryAreNamed() throws {
    let test = try TestLibrary(.snapshot)
    #expect(try test.read().damagedLogs == [])
    try FileManager.default.removeItem(at: test.copy)
    for name in ["catalog.log.damaged-7", "catalog.log.damaged-12-2", "catalog.log.v32-7"] { try test.write("x", to: name) }
    #expect(try test.read().damagedLogs == ["catalog.log.damaged-12-2", "catalog.log.damaged-7"])
}

/// The program reads what LightCraft had in memory: also after hundreds of changes in the log, from
/// segments of the build before, and next to the files from before an upgrade.
@Test(arguments: ExampleLibrary.allCases)
func aLibraryIsReadAsLightCraftReadsIt(_ example: ExampleLibrary) throws {
    let test = try TestLibrary(example), expected = try example.expected
    let library = try test.read()
    let photos = try withExtendedLifetime(test) { try library.photos }
    // `expected.json` doesn't have the date of import. It is the same for all photos of a library.
    let imported = switch example {
    case .snapshot: "2026-12-27T12:20:46"
    case .earlierBuild: "2026-09-28T09:30:00"
    case .log, .random1, .random2, .upgraded: "2026-10-10T12:00:00"
    }
    let expectedPhotos = try expected.photos.map { photo in
        LightCraftPhoto(
            id: photo.id, path: photo.path, fileSize: photo.fileSize, width: photo.width, height: photo.height,
            captured: photo.captured, keywords: photo.keywords.map(keywordLevels), storedKeywords: photo.keywords,
            rating: photo.rating,
            label: photo.label.flatMap(Label.init), flag: try #require(LightCraftPhoto.Flag(rawValue: photo.flag)),
            isDeleted: photo.deleted, isBrowsed: photo.browsed, copyOf: photo.copyOf, imported: secondsOfCapture(imported))
    }
    #expect(photos == expectedPhotos)
    #expect(photos.map { $0.keywords.map(scalars) } == expected.photos.map { $0.keywords.map { scalars(keywordLevels($0)) } })
    #expect(library.photoCount == expected.photos.count)
    #expect(library.changesInLog == expected.replayed)
    #expect(Dictionary(uniqueKeysWithValues: library.labelNames.map { ($0.rawValue, $1) }) == expected.labelNames)

    #expect(library.albums.map { "\($0.id) \($0.name) in \($0.parentID ?? 0), \($0.photoCount)" }
        == expected.albums.map { "\($0.id) \($0.name) in \($0.parent ?? 0), \($0.photos.count)" })
    #expect(library.albums.map(\.isFolder) == expected.albums.map(\.folder))
    #expect(library.albums.map(\.hasCover) == expected.albums.map { $0.cover != nil })
    #expect(library.albums.map(\.isOrderedByHand) == expected.albums.map { $0.order != nil })
    let json = try #require(try JSONSerialization.jsonObject(
        with: Data(contentsOf: example.base.appending(path: "expected.json"))) as? [String: Any])
    let rules = try #require(json["albums"] as? [[String: Any]]).map { $0["smart"] as? NSDictionary }
    #expect(try library.albums.map { try $0.rules.map { try JSONSerialization.jsonObject(with: $0) as? NSDictionary } ?? nil } == rules)

    // LightCraft's tree leaves out what only browsed and deleted photos have, and this one doesn't.
    let hidden = photos.filter { $0.isBrowsed || $0.isDeleted }.flatMap(\.keywords).flatMap { levels in
        levels.indices.map { comparedPath(Array(levels[...$0])) }
    }
    let shown = Set(expected.keywords.map(scalars))
    #expect(Set(library.keywords.map { scalars($0.path) }).isSuperset(of: shown))
    #expect(library.keywords.filter { !shown.contains(scalars($0.path)) }.allSatisfy { hidden.contains(comparedPath($0.path)) })
    #expect(library.keywords.reduce(0) { $0 + $1.synonymCount } == expected.synonyms)
}

/// So that the test above can't compare too little.
@Test func theExamplesHaveWhatTheyAreFor() throws {
    let log = try TestLibrary(.log)
    let changes = try log.text("catalog.log")
    for kind in MemberNames.changes.keys { #expect(changes.contains("\"op\":\"\(kind)\""), "\(kind)") }
    #expect(try FileManager.default.contentsOfDirectory(atPath: log.library.appending(path: "segments").path).count == 4)
    #expect(try ExampleLibrary.random1.expected.replayed == 100)
    let earlier = try TestLibrary(.earlierBuild)
    #expect(try earlier.text(earlier.segmentName()).hasPrefix(#"{"format":"lightcraft-catalog-segment","version":11,"#))
}

/// LightCraft keeps the files of a library that it upgrades. They are named once, and never read.
@Test func copiesFromBeforeAnUpgradeAreCounted() throws {
    let test = try TestLibrary(.upgraded)
    for name in ["catalog.snap.v14-10-2", "catalog.snap.v14", "catalog.snap.tmp"] { try test.write("x", to: name) }
    #expect(try test.read().keptCopies == 3)
    #expect(try TestLibrary(.snapshot).read().keptCopies == 0)
    #expect(!FileManager.default.fileExists(atPath: test.copy.appending(path: "catalog.snap.v14-10").path))
}

/// Of keywords that differ only by case, LightCraft shows the spelling of the first photo that is
/// in the library. A deleted or browsed one only counts if there is no other.
@Test func aKeywordIsSpelledAsInTheLibrary() {
    var tree = KeywordTreeBuilder()
    func photo(_ id: UInt64, _ keyword: String, isDeleted: Bool = false) -> LightCraftPhoto {
        LightCraftPhoto(
            id: id, path: nil, fileSize: 0, width: 1, height: 1, captured: nil, keywords: [keywordLevels(keyword)], storedKeywords: [keyword],
            rating: 0, label: nil, flag: .none, isDeleted: isDeleted, isBrowsed: false, copyOf: nil)
    }
    tree.add(photo(1, "ITALY|ROME", isDeleted: true))
    tree.add(photo(2, " Italy || Rome "))
    tree.add(photo(3, "italy|rome"))
    tree.add(photo(4, "PARIS", isDeleted: true))
    // The first one in the library is spelled like the deleted one.
    tree.add(photo(5, "MILAN", isDeleted: true))
    tree.add(photo(6, "MILAN"))
    tree.add(photo(7, "Milan"))
    #expect(tree.keywords.map(\.path) == [["Italy"], ["Italy", "Rome"], ["PARIS"], ["MILAN"]])
}

/// LightCraft compares keywords in Rust's lower case, which has "ς" at the end of a word. The
/// expected results are from Rust itself.
@Test func keywordsWithASigmaAreOneAsInLightCraft() {
    func paths(_ keywords: [String]) -> [[String]] {
        var tree = KeywordTreeBuilder()
        for keyword in keywords { tree.add(ListedKeyword(levels: keywordLevels(keyword), info: .init())) }
        return tree.keywords.map(\.path)
    }
    #expect(paths(["ΟΔΟΣ", "Οδος", "οδος"]) == [["ΟΔΟΣ"]])
    #expect(paths(["ΟΔΟΣ|ΣΑΜΟΣ", "οδος|σαμος"]) == [["ΟΔΟΣ"], ["ΟΔΟΣ", "ΣΑΜΟΣ"]])
    // Accents and apostrophes don't end a word, but spaces, digits and hyphens do.
    #expect(paths(["ΟΔΟΣ\u{301}", "οδος\u{301}"]).count == 1)
    #expect(paths(["ΟΔΟΣ’Α", "οδοσ’α"]).count == 1)
    #expect(paths(["ΟΔΟΣ ΣΑΜΟΣ", "οδος σαμος"]).count == 1)
    #expect(paths(["ΟΣ-Σ1Σ", "ος-σ1σ"]).count == 1)
    // Alone it isn't at the end of a word. Two that are different to Rust stay two.
    #expect(paths(["Σ", "σ", "ς"]) == [["Σ"], ["ς"]])
    #expect(paths(["ΟΔΟΣ", "οδοσ"]) == [["ΟΔΟΣ"], ["οδοσ"]])
}
