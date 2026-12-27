// Covers no feature file: the takeover from LightCraft isn't part of the app (#470).
import ChidoriDomain
import ChidoriPersistence
import Foundation
import Testing
@testable import LightCraftTakeover

/// What each rule of LightCraft becomes, or why it is refused (#470, section 4).
@Suite struct CollectionRulesTests {
    /// Six photos that both programs have. The maintainer has renamed two labels in LightCraft, and
    /// one of them has the word for another color.
    private func makeTest() throws -> (TestTakeover, items: [Int64]) {
        let test = try TestTakeover()
        test.labelNames = [.green: "To Print", .blue: "Red"]
        try test.addFolder("library/Winter")
        try test.addFolder("library/Winter/Day 1")
        try test.addFolder("library/Winter 2")
        try test.addFolder("library/Later", .notIndexed, knowsSubfolders: false)
        let photos: [(path: String, captured: String?, keywords: [String], label: Label?, flag: LightCraftPhoto.Flag)] = [
            ("library/a.jpg", "2018-12-31T23:59:59", ["Places|Italy|Rome"], .red, .none),
            ("library/Winter/b.jpg", "2019-01-01T00:00:00", ["Places|Italy"], .blue, .reject),
            ("library/Winter/Day 1/c.jpg", "2019-07-14T15:21:07", ["Family|Rome", "Places"], .green, .none),
            ("library/Winter 2/winter.jpg", "2019-07-15T00:00:00", ["Italy"], .yellow, .pick),
            ("library/e.jpg", "2020-02-29T12:00:00", [], nil, .none),
            ("library/f.jpg", nil, ["Italian food"], nil, .reject),
        ]
        let items = try photos.map { photo in
            test.add(photo.path, captured: photo.captured, keywords: photo.keywords, label: photo.label, flag: photo.flag)
            return try test.addItem(photo.path, captured: photo.captured)
        }
        return (test, items)
    }

    struct Row: CustomTestStringConvertible, @unchecked Sendable {
        let rules: [[String: Any]]?
        var match = "all"
        var filter: [String: Any] = [:]
        /// The names of the photos that it finds, or why it is refused.
        let expected: Result<String, Refusals>

        struct Refusals: Error { let reasons: [CollectionRefusal] }

        init(_ rule: [String: Any], _ expected: String) {
            rules = [rule]
            self.expected = .success(expected)
        }

        init(_ rules: [[String: Any]]? = nil, match: String = "all", filter: [String: Any] = [:], _ expected: String) {
            self.rules = rules
            self.match = match
            self.filter = filter
            self.expected = .success(expected)
        }

        init(_ rules: [[String: Any]]? = nil, match: String = "all", filter: [String: Any] = [:], refused: CollectionRefusal...) {
            self.rules = rules
            self.match = match
            self.filter = filter
            expected = .failure(Refusals(reasons: refused))
        }

        var testDescription: String { "\(match) \(rules ?? []) \(filter)" }
    }

    private func check(_ row: Row) async throws {
        let (test, items) = try makeTest()
        let album = test.addSmartAlbum(match: row.match, row.rules, filter: row.filter)
        let run = try test.run()
        let collection = try run.collection(album)
        switch row.expected {
        case .success(let names):
            #expect(collection.state == .new && collection.reasons.isEmpty, "\(collection.reasons)")
            guard let id = collection.id else { return }
            let found = try await run.items(in: id)
            #expect(items.enumerated().filter { found.contains($0.element) }.map { String("abcdef".dropFirst($0.offset).prefix(1)) }.joined() == names)
            #expect(collection.photos == names.count)
        case .failure(let refusals):
            #expect(collection.state == .refused && collection.id == nil)
            #expect(collection.reasons == refusals.reasons)
            #expect(try run.collections().isEmpty)
        }
    }

    // MARK: - Groups

    @Test(arguments: [
        Row([rule("label", "is", "red"), rule("flag", "is", "reject")], "b"),
        Row([rule("label", "is", "red"), rule("flag", "is", "reject")], match: "any", "abf"),
        Row([rule("label", "is", "red"), rule("flag", "is", "reject")], match: "none", "cde"),
        Row([rule("captureDate", "is", "2019"), group("none", [rule("label", "is", "yellow"), group("all", [rule("flag", "is", "reject")])])], "c"),
        Row([], refused: .emptyGroup), Row([], match: "none", refused: .emptyGroup),
        Row([rule("label", "is", "red"), group("any", [])], refused: .emptyGroup),
        Row(refused: .emptyGroup),
        // Everything that is wrong is named, each thing once.
        Row([rule("text", "contains", "x"), group("any", [rule("iso", "gte", 800), rule("iso", "lt", 100)])], match: "any",
            refused: .field("text"), .field("iso")),
        Row(Array(repeating: rule("label", "is", "yellow"), count: 200), refused: .tooManyRules),
        Row((0..<10).reduce([rule("label", "is", "yellow")]) { rules, _ in [group("all", rules)] }, refused: .tooManyRules),
    ])
    func groups(_ row: Row) async throws { try await check(row) }

    // MARK: - Labels and flags

    @Test(arguments: [
        // The word for a color, and the name that the maintainer gave to another one.
        Row(rule("label", "is", "red"), "ab"), Row(rule("label", "is", " RED "), "ab"),
        Row(rule("label", "is", "blue"), "b"), Row(rule("label", "is", "Yellow"), "d"), Row(rule("label", "is", "to print"), "c"),
        Row(rule("label", "isNot", "red"), "cdef"),
        Row(rule("label", "is", "none"), "ef"), Row(rule("label", "isNot", "none"), "abcd"),
        Row([rule("label", "is", "pink")], refused: .value(field: "label", "pink")),
        Row([rule("label", "isNot", "Rot")], refused: .value(field: "label", "Rot")),
        Row([rule("label", "is")], refused: .value(field: "label", "null")),
        Row([rule("label", "contains", "red")], refused: .comparison(field: "label", "contains")),
        Row(rule("flag", "is", "reject"), "bf"), Row(rule("flag", "is", "Rejected "), "bf"),
        Row(rule("flag", "isNot", "reject"), "acde"),
        Row([rule("flag", "is", "pick")], refused: .value(field: "flag", "pick")),
        Row([rule("flag", "isNot", "none")], refused: .value(field: "flag", "none")),
        Row([rule("flag", "lt", "reject")], refused: .comparison(field: "flag", "lt")),
    ])
    func labelsAndFlags(_ row: Row) async throws { try await check(row) }

    /// LightCraft makes text of it, and doesn't find a label without a name by it.
    @Test func aLabelThatIsNoTextIsRefused() throws {
        let (test, _) = try makeTest()
        test.labelNames[.purple] = ""
        let album = test.addSmartAlbum([rule("label", "is", 5)])
        #expect(try test.run().collection(album).reasons == [.value(field: "label", "5")])
    }

    // MARK: - Keywords

    @Test(arguments: [
        // Every word somewhere in the path, also in the name of a parent.
        Row(rule("keywords", "contains", "ITAL"), "abdf"), Row(rule("keywords", "contains", "rome ital"), "a"),
        Row(rule("keywords", "contains", "s|it"), "ab"),
        Row(rule("keywords", "notContains", "rome"), "bdef"),
        // One level, wherever it is, or the full path.
        Row(rule("keywords", "is", " italy "), "abd"), Row(rule("keywords", "is", "Rome"), "ac"),
        Row(rule("keywords", "is", "places|italy"), "b"),
        Row(rule("keywords", "startsWith", "ital"), "df"), Row(rule("keywords", "startsWith", "Places|"), "ab"),
        Row(rule("keywords", "isEmpty"), "e"), Row(rule("keywords", "isNotEmpty"), "abcdf"),
        Row([rule("keywords", "is", "ital")], refused: .noKeyword("ital")),
        Row([rule("keywords", "notContains", "Paris")], refused: .noKeyword("Paris")),
        Row([rule("keywords", "contains", " ")], refused: .value(field: "keywords", " ")),
        Row([rule("keywords", "contains", 2019)], refused: .value(field: "keywords", "2019")),
        Row([rule("keywords", "endsWith", "rome")], refused: .comparison(field: "keywords", "endsWith")),
        Row([rule("keywords", "isNot", "rome")], refused: .comparison(field: "keywords", "isNot")),
    ])
    func keywords(_ row: Row) async throws { try await check(row) }

    /// chidori only knows whether a photo has any keyword, however the rule says that.
    @Test(arguments: [
        Row(rule("keywordCount", "is", 0), "e"), Row(rule("keywordCount", "lte", 0), "e"), Row(rule("keywordCount", "lt", 1), "e"),
        Row(rule("keywordCount", "lt", " 1 "), "e"), Row(rule("keywordCount", "between", [0, 0]), "e"),
        Row(rule("keywordCount", "between", [0, -1]), "e"),
        Row(rule("keywordCount", "gte", 1), "abcdf"), Row(rule("keywordCount", "gt", 0), "abcdf"), Row(rule("keywordCount", "isNot", 0), "abcdf"),
        Row(rule("keywordCount", "gte", "1.0"), "abcdf"),
        Row([rule("keywordCount", "is", 1)], refused: .keywordCount("is", "1")), Row([rule("keywordCount", "isNot", 2)], refused: .keywordCount("isNot", "2")),
        Row([rule("keywordCount", "gte", 2)], refused: .keywordCount("gte", "2")), Row([rule("keywordCount", "gt", 1)], refused: .keywordCount("gt", "1")),
        Row([rule("keywordCount", "lte", 1)], refused: .keywordCount("lte", "1")), Row([rule("keywordCount", "lt", 2)], refused: .keywordCount("lt", "2")),
        Row([rule("keywordCount", "between", [1, 3])], refused: .keywordCount("between", "[1, 3]")),
        Row([rule("keywordCount", "between", [1, 0])], refused: .keywordCount("between", "[1, 0]")),
        // LightCraft allows a little more or less (`num_op`): the first finds photos without any too, the second those with one.
        Row([rule("keywordCount", "gte", 1e-10)], refused: .value(field: "keywordCount", "1e-10")),
        Row([rule("keywordCount", "lte", 0.9999999999)], refused: .value(field: "keywordCount", "0.9999999999")),
        Row([rule("keywordCount", "lte", 0.5)], refused: .value(field: "keywordCount", "0.5")),
        Row([rule("keywordCount", "between", [0, "0.5"])], refused: .value(field: "keywordCount", "[0, 0.5]")),
        // These find everything or nothing in LightCraft.
        Row([rule("keywordCount", "gte", 0)], refused: .keywordCount("gte", "0")), Row([rule("keywordCount", "lt", 0)], refused: .keywordCount("lt", "0")),
        Row([rule("keywordCount", "is")], refused: .value(field: "keywordCount", "null")),
        Row([rule("keywordCount", "is", "none")], refused: .value(field: "keywordCount", "none")),
        Row([rule("keywordCount", "between", [0])], refused: .value(field: "keywordCount", "[0]")),
        Row([rule("keywordCount", "contains", 0)], refused: .comparison(field: "keywordCount", "contains")),
    ])
    func numbersOfKeywords(_ row: Row) async throws { try await check(row) }

    @Test func theReportSaysThatKeywordsAreNotCounted() throws {
        let (test, _) = try makeTest()
        test.addSmartAlbum([rule("keywordCount", "gte", 3)])
        #expect(try test.run().report.text.contains("Smart: chidori doesn't count keywords, so it has nothing for “keywordCount gte 3”. It only knows whether a photo has any"))
    }

    /// `Photo::keyword_count` in LightCraft's `model.rs`: without spaces around them, each once in any
    /// case, and those with several levels as one.
    @Test func keywordsAreCountedAsInLightCraft() throws {
        var keywords = KeywordSets()
        let lists: [([String], count: Int)] = [
            ([], 0), ([" ", ""], 0), (["Places|Italy|Rome", "Food"], 2), (["Food", " food ", "FOOD"], 1), (["a|b", "a | b"], 2),
        ]
        let sets = lists.map { list, _ in keywords.position(of: .init(texts: Set(list.map { keywords.position(ofText: $0) }).sorted())) }
        // chidori has another one here, which LightCraft doesn't know.
        let other = keywords.position(of: .init(texts: [], hasOthers: true))
        func found(_ op: String, _ value: Any) throws -> [Int32] {
            let filter = MadeUpAlbum.filter(["ruleSet": ["match": "all", "rules": [rule("keywordCount", op, value)]]])
            var rules = LightCraftRules([1: try AlbumFilter(JSONSerialization.data(withJSONObject: filter))], labelNames: [:], keywords)
            let made = rules.test(for: 1), test = try #require(made)
            return (sets + [other]).filter {
                test(RulePhoto(path: "", captured: "", keywords: $0, label: nil, isRejected: false, isHidden: false))
            }
        }
        for count in 0...3 {
            let expected = zip(sets, lists).filter { $0.1.count == count }.map(\.0) + (count == 1 ? [other] : [])
            #expect(try found("is", count) == expected, "\(count)")
        }
        #expect(try found("gte", 2) == [sets[2], sets[4]] && found("between", [2, 1]).count == 4 && found("isNot", "1").count == 4)
    }

    /// "Placesmore" isn't inside "Places".
    @Test func aNameThatOnlyBeginsLikeAnotherIsAnotherKeyword() async throws {
        let test = try TestTakeover()
        var items: [String: Int64] = [:]
        for keyword in ["Places", "Placesmore", "Places|Italy", "Places|Italymore", "Places|Italy|Rome", "Placesmore|Italy"] {
            let path = "library/\(items.count).jpg"
            test.add(path, keywords: [keyword])
            items[keyword] = try test.addItem(path)
        }
        let top = test.addSmartAlbum("Top", nil, filter: ["keyword": "Places"])
        let nested = test.addSmartAlbum("Nested", nil, filter: ["keyword": "places|italy"])
        let run = try test.run()
        func found(_ album: UInt64) async throws -> Set<String> {
            let found = try await run.items(in: #require(run.collection(album).id))
            return Set(items.filter { found.contains($0.value) }.keys)
        }
        #expect(try await found(top) == ["Places", "Places|Italy", "Places|Italymore", "Places|Italy|Rome"])
        #expect(try await found(nested) == ["Places|Italy", "Places|Italy|Rome"])
    }

    /// chidori names keywords by ID, so the report has to say which ones they are now.
    @Test func theReportNamesTheTopmostKeywordsThatFit() async throws {
        let (test, _) = try makeTest()
        let nested = test.addSmartAlbum([rule("keywords", "contains", "Ital")]), one = test.addSmartAlbum([rule("keywords", "is", "Places|Italy")])
        let run = try test.run()
        #expect(try run.collection(nested).keywordRules == [
            .init(text: "Ital", keywords: [["Places", "Italy"], ["Italy"], ["Italian food"]].map { .init(path: $0, includesNested: true) }),
        ])
        #expect(try run.collection(one).keywordRules == [.init(text: "Places|Italy", keywords: [.init(path: ["Places", "Italy"], includesNested: false)])])
        #expect(run.report.text.contains("Smart: “Places|Italy” stands for Places|Italy\n"))
        #expect(run.report.text.contains("Smart: “Ital” stands for Places|Italy and all inside, Italy and all inside, "))
    }

    /// He left it out, so what its photos had isn't in chidori.
    @Test func aRuleWithAKeywordThatWasLeftOutIsRefused() throws {
        let (test, _) = try makeTest()
        try test.leaveOut("Family")
        let rome = test.addSmartAlbum([rule("keywords", "notContains", "rome")]), italy = test.addSmartAlbum([rule("keywords", "is", "italy")])
        let run = try test.run()
        #expect(try run.collection(rome).reasons == [.missingKeyword(["Family", "Rome"])])
        #expect(try run.collection(italy).state == .new)
    }

    /// The filter bar's keyword finds those inside it too.
    @Test func aKeywordInsideThatOfTheFilterCanBeLeftOut() throws {
        let (test, _) = try makeTest()
        try test.leaveOut("Places|Italy|Rome")
        let album = test.addSmartAlbum("Places", nil, filter: ["keyword": "Places"])
        #expect(try test.run().collection(album).reasons == [.missingKeyword(["Places", "Italy", "Rome"])])
    }

    // MARK: - Dates

    @Test(arguments: [
        Row(rule("captureDate", "is", "2019"), "bcd"), Row(rule("captureDate", "is", "2019-07"), "cd"),
        Row(rule("captureDate", "is", " 2019-07-14 "), "c"), Row(rule("captureDate", "is", "2019-07-14 15"), "c"),
        Row(rule("captureDate", "is", "2019-07-14T15:21"), "c"), Row(rule("captureDate", "is", "2019-07-14T15:21:07"), "c"),
        Row(rule("captureDate", "after", "2018"), "bcde"), Row(rule("captureDate", "after", "2019-07-14"), "de"),
        Row(rule("captureDate", "after", "2019-07-14T15:21:07"), "de"), Row(rule("captureDate", "before", "2019"), "a"),
        Row(rule("captureDate", "before", "2019-07-14T15:21:07"), "ab"),
        Row(rule("captureDate", "between", ["2019-07-14", "2020-02"]), "cde"), Row(rule("captureDate", "between", ["2019-07-14", "2019"]), "cd"),
        Row(rule("captureDate", "is", "2020-02-29"), "e"),
        Row([rule("captureDate", "is", "2019-02-29")], refused: .value(field: "captureDate", "2019-02-29")),
        Row([rule("captureDate", "is", "2019-13")], refused: .value(field: "captureDate", "2019-13")),
        Row([rule("captureDate", "is", "2019-07-14T24")], refused: .value(field: "captureDate", "2019-07-14T24")),
        Row([rule("captureDate", "is", "2019-07-14T15:21:60")], refused: .value(field: "captureDate", "2019-07-14T15:21:60")),
        Row([rule("captureDate", "is", "2019-7")], refused: .value(field: "captureDate", "2019-7")),
        Row([rule("captureDate", "is", "2019-07-14T15:21:07.250")], refused: .value(field: "captureDate", "2019-07-14T15:21:07.250")),
        Row([rule("captureDate", "is", 2019)], refused: .value(field: "captureDate", "2019")),
        Row([rule("captureDate", "between", ["2020", "2019"])], refused: .value(field: "captureDate", "[2020, 2019]")),
        Row([rule("captureDate", "between", ["2020"])], refused: .value(field: "captureDate", "[2020]")),
        Row([rule("captureDate", "inLast", ["n": 3, "unit": "months"])], refused: .comparison(field: "captureDate", "inLast")),
        Row([rule("captureDate", "notInLast", 30)], refused: .comparison(field: "captureDate", "notInLast")),
        Row([rule("captureDate", "isEmpty")], refused: .comparison(field: "captureDate", "isEmpty")),
        Row([rule("importDate", "is", "2019")], refused: .field("importDate")),
    ])
    func dates(_ row: Row) async throws { try await check(row) }

    // MARK: - Paths

    @Test(arguments: [
        Row(rule("filePath", "contains", "WINTER"), "bcd"), Row(rule("filePath", "contains", " /winter/ "), "bc"),
        Row(rule("filePath", "contains", "winter/day"), "c"), Row(rule("filePath", "contains", "Winter\\Day 1\\"), "c"),
        Row(rule("filePath", "contains", "2/winter.j"), "d"),
        Row(rule("filePath", "notContains", "/Winter/"), "adef"),
        // The full path of a folder.
        Row(rule("filePath", "contains", "/Volumes/photos/library/Winter/"), "bc"),
        Row(rule("filePath", "notContains", "/volumes/PHOTOS/library/winter/day 1/"), "abdef"),
        Row(rule("filePath", "contains", "/Volumes/photos/library/"), "abcdef"),
        // In LightCraft, the first ones find everything.
        Row([rule("filePath", "contains", "Library")], refused: .outsideRoot("Library")),
        Row([rule("filePath", "contains", "/Volumes/photos/")], refused: .outsideRoot("/Volumes/photos/")),
        Row([rule("filePath", "notContains", "/")], refused: .outsideRoot("/")),
        Row([rule("filePath", "contains", "library/")], refused: .outsideRoot("library/")),
        Row([rule("filePath", "contains", "library/Winter/")], refused: .outsideRoot("library/Winter/")),
        Row([rule("filePath", "contains", "y/winter")], refused: .outsideRoot("y/winter")),
        // This is also the beginning of "Winter 2".
        Row([rule("filePath", "contains", "/Volumes/photos/library/Winter")], refused: .noSlashAtTheEnd("/Volumes/photos/library/Winter")),
        Row([rule("filePath", "contains", "/volumes/photos/LIBRARY")], refused: .noSlashAtTheEnd("/volumes/photos/LIBRARY")),
        Row([rule("filePath", "contains", "/Volumes/photos/library 2")], refused: .outsideRoot("/Volumes/photos/library 2")),
        Row([rule("filePath", "contains", "/Volumes/photos")], refused: .outsideRoot("/Volumes/photos")),
        Row([rule("filePath", "contains", "/Volumes/photos/other/")], refused: .outsideRoot("/Volumes/photos/other/")),
        Row([rule("filePath", "contains", "/Volumes/other/")], refused: .outsideRoot("/Volumes/other/")),
        Row([rule("filePath", "contains", "/Volumes/photos/library/Summer/")], refused: .unknownFolder("/Volumes/photos/library/Summer/")),
        Row([rule("filePath", "contains", "  ")], refused: .value(field: "filePath", "  ")),
        Row([rule("filePath", "contains", "a//b")], refused: .value(field: "filePath", "a//b")),
        Row([rule("filePath", "contains", "Win\u{200B}ter")], refused: .value(field: "filePath", "Win\u{200B}ter")),
        Row([rule("filePath", "contains", 2019)], refused: .value(field: "filePath", "2019")),
        Row([rule("filePath", "startsWith", "/Volumes/photos/library/Winter/")], refused: .comparison(field: "filePath", "startsWith")),
        Row([rule("fileName", "contains", "winter")], refused: .field("fileName")),
    ])
    func paths(_ row: Row) async throws { try await check(row) }

    /// To Swift, a backslash with an accent after it is another character than a backslash.
    @Test func aBackslashBeforeAnAccentSeparatesNames() async throws {
        let (test, _) = try makeTest()
        test.add("library/Winter/\u{301}x.jpg")
        let item = try test.addItem("library/Winter/\u{301}x.jpg"), album = test.addSmartAlbum([rule("filePath", "contains", "Winter\\\u{301}x")])
        let run = try test.run()
        #expect(try await run.items(in: #require(run.collection(album).id)) == [item])
    }

    /// Nobody knows which of its two names each program has read.
    @Test func aFolderWithASecondSpellingIsRefused() throws {
        let (test, _) = try makeTest()
        try test.change { try $0.execute(sql: "UPDATE folders SET other_name = 'WINTER' WHERE canonical_key = 'library/winter'") }
        let folder = "/Volumes/photos/library/Winter/Day 1/"
        let album = test.addSmartAlbum([rule("filePath", "contains", folder)])
        #expect(try test.run().collection(album).reasons == [.unknownFolder(folder)])
    }

    /// LightCraft finds only the photos whose path begins with the mount point in the rule. chidori has
    /// one folder for all of them.
    @Test func aPathIsComparedWithEachMountPoint() async throws {
        let (test, items) = try makeTest()
        test.mountPoints = ["/Volumes/photos", "/Volumes/archive"]
        func folder(_ path: String) -> UInt64 { test.addSmartAlbum([rule("filePath", "contains", path)]) }
        let above = folder("archive"), other = folder("/Volumes/archive/library/Winter 2/"), own = folder("/Volumes/photos/library/Winter 2/")
        // One photo below it is enough.
        test.add("/Volumes/archive/library/Winter/Day 1/new.jpg")
        let mixed = folder("/Volumes/photos/library/Winter/")
        let run = try test.run()
        #expect(try run.collection(above).reasons == [.outsideRoot("archive")])
        #expect(try run.collection(other).reasons == [.severalMountPoints("/Volumes/archive/library/Winter 2/")])
        #expect(try run.collection(mixed).reasons == [.severalMountPoints("/Volumes/photos/library/Winter/")])
        #expect(try await run.items(in: #require(run.collection(own).id)) == [items[3]])
    }

    // MARK: - The rest

    /// In LightCraft, a rejected photo keeps its stars. In chidori it never has any, and the
    /// takeover leaves stars out.
    @Test(arguments: ["is", "isNot", "gte", "lte", "gt", "lt", "between"])
    func starsAreRefused(_ op: String) async throws {
        try await check(Row([rule("rating", op, op == "between" ? [1, 3] : 3)], refused: .field("rating")))
    }

    @Test(arguments: [
        Row(filter: ["flag": "reject"], "bf"), Row(filter: ["label": "red"], "a"), Row(filter: ["labels": ["red", "yellow"]], "ad"),
        Row(filter: ["keyword": "places|ITALY"], "ab"), Row(filter: ["keyword": "Rome"], refused: .noKeyword("Rome")),
        Row([rule("label", "is", "blue"), rule("label", "is", "yellow")], match: "any", filter: ["flag": "reject", "labels": ["yellow", "blue"]], "b"),
        Row(filter: ["flag": "pick"], refused: .value(field: "flag", "pick")),
        Row([rule("label", "is", "red")], filter: ["text": "x", "deleted": true, "rating": 1, "ratingOp": "exactly"],
            refused: .filter("deleted"), .filter("rating"), .filter("ratingOp"), .filter("text")),
        Row(filter: ["flags": ["reject"], "only": [1], "onlyNone": true], refused: .filter("flags"), .filter("only"), .filter("onlyNone")),
        Row(filter: ["kind": "image", "edited": false, "date": "2019", "folder": "/", "subfolders": true],
            refused: .filter("date"), .filter("edited"), .filter("folder"), .filter("kind"), .filter("subfolders")),
        Row([rule("label", "is", "yellow")], filter: ["flags": [] as [String], "only": [] as [Int], "onlyNone": false], "d"),
        // Each of these adds more to the one without the "s", or stands alone.
        Row(filter: ["flag": "reject", "albums": [] as [Int], "dates": [] as [String], "keywords": [] as [String], "libraryFolders": [] as [String]], "bf"),
        Row(filter: ["flag": "reject", "albums": [99]], refused: .filter("albums")),
        Row(filter: ["keyword": "Italy", "keywords": ["Family"]], refused: .filter("keywords")),
        Row(filter: ["keywords": ["Italy"]], refused: .filter("keywords")),
        Row(filter: ["date": "2019", "dates": ["2020"]], refused: .filter("date"), .filter("dates")),
        Row(filter: ["dates": ["2020"]], refused: .filter("dates")),
        Row(filter: ["libraryFolders": ["/Volumes/photos/library/Winter"]], refused: .filter("libraryFolders")),
    ])
    func theFilterOutsideOfTheRules(_ row: Row) async throws { try await check(row) }

    /// Another collection in the list is one that this one uses. So a loop through it is seen.
    @Test func aCollectionInTheListOfTheFilterIsUsed() throws {
        let (test, _) = try makeTest()
        let one = test.addSmartAlbum("One", nil, filter: ["albums": [2]]), two = test.addSmartAlbum([rule("album", "is", 1)])
        let run = try test.run()
        for album in [one, two] { #expect(try run.collection(album).reasons == [.loop]) }
    }

    /// The reader knows all of these. Whoever adds one to it has to decide here too.
    @Test func everyOtherFieldIsRefused() throws {
        let test = try TestTakeover()
        let known: Set = ["flag", "label", "album", "filePath", "keywords", "keywordCount", "captureDate"]
        let fields = CatalogFormat.ruleFields.subtracting(known).sorted()
        try #require(fields.contains("truncated"))
        let albums = fields.map { test.addSmartAlbum($0, [rule($0, "is", 1)]) }
        let run = try test.run()
        for (field, album) in zip(fields, albums) { #expect(try run.collection(album).reasons == [.field(field)]) }
    }
}
