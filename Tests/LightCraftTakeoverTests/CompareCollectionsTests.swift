// Covers no feature file: the takeover from LightCraft isn't part of the app (#470).
import ChidoriDomain
import ChidoriPersistence
import Foundation
import GRDB
import Testing
@testable import LightCraftTakeover

/// Each new collection is compared with the photos that it has in LightCraft. If they differ, the
/// report says how and why, or the collection is refused.
@Suite struct CompareCollectionsTests {
    private typealias Difference = TakeoverReport.Collection.Difference

    private func difference(_ reason: Difference.Reason, more: Int = 0, fewer: Int = 0, _ paths: String...) -> Difference {
        Difference(reason: reason, more: more, fewer: fewer, paths: paths)
    }

    /// Adds the same photo to both programs, unless one of them has something else.
    @discardableResult
    private func add(
        _ name: String, to test: TestTakeover, captured: String? = nil, inChidori: String? = nil, kind: MediaKind = .photo,
        keywords: [String] = [], label: Label? = nil, flag: LightCraftPhoto.Flag = .none
    ) throws -> Int64 {
        test.add("library/" + name, captured: captured, keywords: keywords, label: label, flag: flag)
        return try test.addItem("library/" + name, captured: inChidori ?? captured, kind: kind)
    }

    // MARK: - The photos differ

    @Test func theReportSaysWhichPhotosDifferAndWhy() async throws {
        let test = try TestTakeover()
        try add("plain.jpg", to: test, captured: "2019-07-14T12:00:00", keywords: ["Family"], label: .red)
        // The maintainer leaves "Junk" out, and has given other things in chidori already.
        try add("junk.jpg", to: test, captured: "2019-07-14T12:00:00", keywords: ["Junk"])
        try add("raw.xyz", to: test, captured: "2019-07-14T12:00:00", kind: .unsupported, keywords: ["Family"], flag: .reject)
        try test.leaveOut("Junk")
        test.add("library/deleted.jpg", label: .red, isDeleted: true)
        test.add("library/browsed.jpg", label: .red, isBrowsed: true)
        for name in ["deleted", "browsed"] { try test.addItem("library/\(name).jpg") }
        test.add("library/blue.jpg", label: .blue)
        try test.addItem("library/blue.jpg", label: .red)
        test.add("library/stars.jpg", flag: .reject)
        try test.addItem("library/stars.jpg", rating: 3)
        test.add("library/scan.jpg", captured: "2019-07-20T08:00:00")
        try test.addItem("library/scan.jpg")
        test.add("library/clock.jpg", captured: "2019-07-20T08:00:00")
        try test.addItem("library/clock.jpg", captured: "2020-01-01T00:00:00")
        // A virtual copy with another label.
        let original = test.add("library/twice.jpg", label: .green)
        test.add("library/twice.jpg", label: .purple, copyOf: original)
        try test.addItem("library/twice.jpg")
        try test.addItem("library/own.jpg", keywords: [["Family"]])
        test.add("library/own.jpg")
        // chidori has this one alone, so it can't differ.
        try test.addItem("library/only here.jpg", captured: "2019-07-01T00:00:00", label: .red)

        let empty = test.addSmartAlbum("Empty", [rule("keywords", "isEmpty")])
        let family = test.addSmartAlbum("Family", [rule("keywords", "is", "family")])
        let red = test.addSmartAlbum("Red", [rule("label", "is", "red")])
        let purple = test.addSmartAlbum("Purple", [rule("label", "is", "purple")])
        let rejected = test.addSmartAlbum("Rejected", [rule("flag", "is", "reject")])
        let july = test.addSmartAlbum("July", [rule("captureDate", "is", "2019-07")])
        let green = test.addSmartAlbum("Green", [rule("label", "is", "green")])
        let user = test.addSmartAlbum("User", [rule("album", "is", Int(purple)), rule("filePath", "contains", ".jpg")])
        let run = try test.run()
        func differences(_ album: UInt64) throws -> [Difference] {
            let collection = try run.collection(album)
            #expect(collection.state == .new && collection.isCompared)
            return collection.differences
        }
        #expect(try differences(empty) == [
            difference(.hidden, more: 2, "library/deleted.jpg", "library/browsed.jpg"), difference(.unsupported, more: 1, "library/raw.xyz"),
            difference(.keywordLeftOut, more: 1, "library/junk.jpg"), difference(.otherKeywords, fewer: 1, "library/own.jpg"),
        ])
        #expect(try differences(family) == [
            difference(.unsupported, fewer: 1, "library/raw.xyz"), difference(.otherKeywords, more: 1, "library/own.jpg"),
        ])
        #expect(try differences(red) == [
            difference(.hidden, more: 2, "library/deleted.jpg", "library/browsed.jpg"), difference(.otherLabel, more: 1, "library/blue.jpg"),
        ])
        #expect(try differences(purple) == [difference(.severalRecords, fewer: 1, "library/twice.jpg")])
        #expect(try differences(rejected) == [
            difference(.unsupported, fewer: 1, "library/raw.xyz"), difference(.otherRejection, fewer: 1, "library/stars.jpg"),
        ])
        #expect(try differences(july) == [
            difference(.unsupported, fewer: 1, "library/raw.xyz"), difference(.fileDate, fewer: 1, "library/scan.jpg"),
            difference(.otherDate, fewer: 1, "library/clock.jpg"),
        ])
        #expect(try differences(green).isEmpty)
        // It comes along with what it uses.
        #expect(try differences(user) == [difference(.severalRecords, fewer: 1, "library/twice.jpg")])
        #expect(run.report.comparedPhotos == 11)

        let text = run.report.text
        #expect(text.contains("7 OF THEM FIND OTHER PHOTOS than in LightCraft, see part 3"))
        #expect(text.contains("    1 fewer: chidori knows no capture date. LightCraft may have taken the date of the file. Such as library/scan.jpg\n"))
        let sections = try [
            "find OTHER PHOTOS than in LightCraft, of the 11 that both have", "Red — 5 photos, new", "that find the same", "Green — 1 photos, new",
        ].map { try #require(text.range(of: $0)).lowerBound }
        #expect(sections == sections.sorted())
    }

    @Test func aMovedPhotoIsInAnotherFolder() async throws {
        let test = try TestTakeover()
        for name in ["Old", "New"] { try test.addFolder("library/" + name) }
        test.add("library/Old/a.jpg")
        try test.addItem("library/New/a.jpg")
        let old = test.addSmartAlbum([rule("filePath", "contains", "/Old/")]), new = test.addSmartAlbum([rule("filePath", "contains", "/Volumes/photos/library/New/")])
        // Without his word, nothing is taken from it, and nobody knows whether it is the same photo.
        #expect(try test.run().report.comparedPhotos == 0)
        test.includesMoved = true
        let run = try test.run()
        #expect(try run.collection(old).differences == [difference(.moved, fewer: 1, "library/New/a.jpg")])
        #expect(try run.collection(new).differences == [difference(.moved, more: 1, "library/New/a.jpg")])
    }

    // MARK: - The rules differ

    /// chidori compares text in paths as it compares names: "ß" is "ss", "ς" is "σ", and it doesn't
    /// matter how an accent is stored. LightCraft only makes them lower case.
    @Test(arguments: [
        ("Hauptstra\u{DF}e", "strasse", nil), ("Hauptstra\u{DF}e", "stra\u{DF}e", ["Hauptstra\u{DF}e"]),
        ("Cafe\u{301}", "caf\u{E9}", nil), ("Cafe\u{301}", "CAFE\u{301}", ["Cafe\u{301}"]), ("Caf\u{E9}", "CAF\u{C9}", ["Caf\u{E9}"]),
        ("\u{39F}\u{394}\u{39F}\u{3A3}", "\u{3BF}\u{3B4}\u{3BF}\u{3C3}", nil),
        ("\u{39F}\u{394}\u{39F}\u{3A3}", "/\u{3BF}\u{3B4}\u{3BF}\u{3C2}/", ["\u{39F}\u{394}\u{39F}\u{3A3}"]),
        // LightCraft would find it here, but not in chidori's path.
        ("Winter", "strasse", []),
    ] as [(String, String, [String]?)])
    func textThatIsComparedInAnotherWayIsRefused(_ folder: String, _ text: String, _ found: [String]?) async throws {
        let test = try TestTakeover()
        try test.addFolder("library/" + folder)
        let item = try add(folder + "/a.jpg", to: test)
        try add("b.jpg", to: test)
        let trips = test.addAlbumFolder("Trips")
        let album = test.addSmartAlbum("Text", in: trips, [rule("filePath", "contains", text)])
        let opposite = test.addSmartAlbum("Opposite", in: trips, [rule("filePath", "notContains", text)])
        let run = try test.run()
        if let found {
            #expect(try await run.items(in: #require(run.collection(album).id)) == (found.isEmpty ? [] : [item]))
            for album in [album, opposite] { #expect(try run.collection(album).differences.isEmpty) }
        } else {
            let path = try #require(try test.open().mediaItems(ids: [item]).first).path.displayPath
            #expect(try run.collection(album).reasons == [.findsOthers(more: 1, fewer: 0, paths: [path])])
            #expect(try run.collection(opposite).reasons == [.findsOthers(more: 0, fewer: 1, paths: [path])])
            #expect(try run.collections().isEmpty && run.collectionFolders().isEmpty)
            #expect(run.report.text.contains("Trips > Text: its rules would find other photos in chidori than LightCraft's rules do for the same labels, keywords and dates (1 more, 0 fewer), such as "))
        }
    }

    // MARK: - Keywords that only chidori has

    /// "Places|Tokyo" and what he has moved into "Places" aren't there in LightCraft.
    @Test func keywordsInsideAreNamedOneByOneIfChidoriHasOthersThere() async throws {
        let test = try TestTakeover()
        test.listed = ["Places|Italy|Rome", "Places|Paris"]
        let rome = try add("rome.jpg", to: test, keywords: ["Places|Italy|Rome"])
        let paris = try add("paris.jpg", to: test, keywords: ["Places|Paris"]), top = try add("top.jpg", to: test, keywords: ["Places"])
        try add("tokyo.jpg", to: test)
        let tokyo = try #require(try test.open().mediaItems(ids: [rome, paris, top].map { $0 + 1 }).last).id
        try test.give(tokyo, [["Places", "Tokyo"]])
        let words = test.addSmartAlbum([rule("keywords", "contains", "place")]), filter = test.addSmartAlbum("Filter", nil, filter: ["keyword": "places"])
        let run = try test.run()
        for album in [words, filter] {
            let collection = try run.collection(album)
            #expect(collection.keywordRules.first?.keywords == [
                .init(path: ["Places"], includesNested: false), .init(path: ["Places", "Italy"], includesNested: true),
                .init(path: ["Places", "Paris"], includesNested: true),
            ])
            #expect(collection.differences.isEmpty)
            #expect(try await run.items(in: #require(collection.id)) == [rome, paris, top])
        }
        #expect(run.report.text.contains("stands for Places, Places|Italy and all inside, Places|Paris and all inside\n"))
    }

    /// He has renamed a keyword in chidori, and LightCraft has got one with that name since, in another
    /// case. The second photo has spaces between the levels, which LightCraft doesn't ignore in a path.
    @Test func keywordsThatAreOneInChidoriAreTheReason() throws {
        let test = try TestTakeover()
        try add("tea.jpg", to: test, keywords: ["Tea"])
        try test.putInPlace(test.run())
        try test.change { try $0.execute(sql: "UPDATE keywords SET name = 'Caf\u{E9}', canonical_name = 'caf\u{E9}' WHERE name = 'Tea'") }
        try add("cafe.jpg", to: test, keywords: ["CAF\u{C9}"])
        try add("spaces.jpg", to: test, keywords: ["Places | Italy"])
        let tea = test.addSmartAlbum("Tea", [rule("keywords", "is", "tea")]), italy = test.addSmartAlbum("Italy", [rule("keywords", "is", "places|italy")])
        let run = try test.run()
        #expect(try run.collection(tea).differences == [difference(.mergedKeywords, more: 1, "library/cafe.jpg")])
        #expect(try run.collection(italy).differences == [difference(.mergedKeywords, more: 1, "library/spaces.jpg")])
        #expect(run.report.text.contains("1 more: keywords that are different in LightCraft, or written in different ways, are one keyword in chidori"))
    }

    /// Both count for "is 3", although LightCraft knows neither.
    @Test func everyKeywordThatOnlyChidoriHasCounts() throws {
        let test = try TestTakeover()
        try test.give(try add("own.jpg", to: test, keywords: ["Family"]), [["Mine"], ["Yours"]])
        try add("same.jpg", to: test, keywords: ["Family"])
        let one = test.addSmartAlbum("One", [rule("keywordCount", "is", 1)]), three = test.addSmartAlbum("Three", [rule("keywordCount", "is", 3)])
        let run = try test.run()
        #expect(try run.collection(one).differences == [difference(.otherKeywords, fewer: 1, "library/own.jpg")])
        #expect(try run.collection(three).differences == [difference(.otherKeywords, more: 1, "library/own.jpg")])
        let answer = try test.check(run)
        #expect(answer.passed, "\(answer.text)")
    }

    /// LightCraft counts two, and chidori one: he has renamed "Tea" in chidori to the other one's name.
    @Test func keywordsThatAreOneInChidoriCountAsOne() throws {
        let test = try TestTakeover()
        try add("tea.jpg", to: test, keywords: ["Tea"])
        try test.putInPlace(test.run())
        try test.change { try $0.execute(sql: "UPDATE keywords SET name = 'Coffee', canonical_name = 'coffee' WHERE name = 'Tea'") }
        try add("both.jpg", to: test, keywords: ["Tea", "Coffee"])
        let one = test.addSmartAlbum("One", [rule("keywordCount", "is", 1)]), two = test.addSmartAlbum("Two", [rule("keywordCount", "gt", 1)])
        let run = try test.run()
        #expect(try run.collection(one).differences == [difference(.mergedKeywords, more: 1, "library/both.jpg")])
        #expect(try run.collection(two).differences == [difference(.mergedKeywords, fewer: 1, "library/both.jpg")])
        let answer = try test.check(run)
        #expect(answer.passed, "\(answer.text)")
    }

    // MARK: - Photos that can't be compared

    /// A photo for each reason why it isn't compared, most of them in "Red", and one that is.
    @Test func theReportSaysHowManyPhotosCouldNotBeCompared() throws {
        let test = try TestTakeover()
        for folder in ["Old", "New", "New 2"] { try test.addFolder("library/" + folder) }
        try test.addFolder("library/Later", .notIndexed)
        try add("same.jpg", to: test, label: .red)
        for name in ["1", "2"] { test.add("library/Later/\(name).jpg", label: .red) }
        test.add("library/Later/copy.jpg", label: .red, copyOf: 2)
        test.add("library/Later/deleted.jpg", label: .red, isDeleted: true)
        test.add("library/Later/blue.jpg", label: .blue)
        test.add("library/size.jpg", size: 2_000, label: .red)
        try test.addItem("library/size.jpg")
        test.add("library/Old/moved.jpg", label: .red)
        try test.addItem("library/New/moved.jpg")
        test.add("library/Old/twice.jpg", size: 3_000, label: .red)
        for folder in ["New", "New 2"] { try test.addItem("library/\(folder)/twice.jpg", size: 3_000) }
        test.add("library/Old/gone.jpg", size: 4_000, label: .green)

        let red = test.addSmartAlbum("Red", [rule("label", "is", "red")]), blue = test.addSmartAlbum("Blue", [rule("label", "is", "blue")])
        let user = test.addSmartAlbum("User", [rule("album", "is", Int(red)), rule("filePath", "contains", "/Later/")])
        let green = test.addSmartAlbum("Green", [rule("label", "is", "green")]), purple = test.addSmartAlbum("Purple", [rule("label", "is", "purple")])
        let none = test.addSmartAlbum("None", [rule("label", "is", "none")]), refused = test.addSmartAlbum("Refused", [rule("rating", "gte", 0)])
        let run = try test.run()
        func check(_ album: UInt64, _ compared: Int, _ uncompared: [(PhotoResult, Int)]) throws {
            let collection = try run.collection(album)
            #expect(collection.comparedPhotos == compared && collection.uncompared == uncompared.map { .init(reason: $0, count: $1) }, "\(collection)")
        }
        try check(red, 1, [(.moved, 1), (.notIndexed, 3), (.otherSize, 1), (.ambiguous, 1)])
        try check(blue, 0, [(.notIndexed, 1)])
        try check(user, 0, [(.notIndexed, 3)])
        try check(green, 0, [(.gone, 1)])
        try check(purple, 0, [])
        try check(none, 0, [])
        try check(refused, 0, [])

        let text = run.report.text
        #expect(text.contains("5 of them have NO PHOTO that could be compared"))
        #expect(text.contains("""
            NOBODY KNOWS YET whether they find the same
              Blue — 0 photos, new. 1 of its photos in LightCraft couldn't be compared: 1 not indexed yet
              User — 0 photos, new. 3 of its photos in LightCraft couldn't be compared: 3 not indexed yet
              Green — 0 photos, new. 1 of its photos in LightCraft couldn't be compared: 1 gone
              Purple — 0 photos, new
              None — 4 photos, new

            """))
        #expect(text.contains("""
            also those that LightCraft doesn't have
              Red — 1 photos, new. 6 of its photos in LightCraft couldn't be compared: 1 probably moved, not taken, 3 not indexed yet, \
            1 with another file size, 1 that fit more than one photo

            """))

        // The moved one is taken and the folder is indexed now.
        try test.putInPlace(run)
        test.includesMoved = true
        try test.change { try $0.execute(sql: "UPDATE folders SET index_state = 'indexed'") }
        for name in ["1", "2", "copy", "blue"] { try test.addItem("library/Later/\(name).jpg") }
        let second = try test.run()
        #expect(try second.collection(red).comparedPhotos == 5 && second.collection(red).uncompared.map(\.reason) == [.otherSize, .ambiguous])
        #expect(try second.collection(blue).comparedPhotos == 1 && second.collection(blue).uncompared.isEmpty)
        #expect(second.report.text.contains("NOBODY KNOWS YET whether they find the same\n  Green — taken by an earlier run. 1 of its"))
    }

    /// Millions of photos may not be there, so they are counted in batches.
    @Test func photosOfAllBatchesAreCounted() throws {
        let filter = try AlbumFilter(Data(#"{"keyword":"Places","label":"red"}"#.utf8))
        for batchSize in [1, 3, 7, 100] {
            var photos = UncomparedPhotos([5: filter], labelNames: [:], batchSize: batchSize)
            for id in 1...7 as ClosedRange<UInt64> {
                let keyword = id % 2 == 0 ? "Places|\(id)" : id == 7 ? "Places" : "Family|\(id)"
                photos.add(LightCraftPhoto(
                    id: id, path: "/\(id).jpg", fileSize: 1, width: 1, height: 1, captured: nil, keywords: [keywordLevels(keyword)],
                    storedKeywords: [keyword], rating: 0, label: .red, flag: .none, isDeleted: false, isBrowsed: false, copyOf: nil),
                    id > 4 ? .gone : .notIndexed)
            }
            #expect(photos.countAll() == [5: [.notIndexed: 2, .gone: 2]])
        }
    }

    // MARK: - Running again

    /// chidori finds "\u{DF}" by "ss", and LightCraft doesn't. The first run has no photo that shows it.
    /// Nothing has changed since, so that mustn't be the reason.
    @Test func aWrongTranslationIsNotTakenForAChange() throws {
        let test = try TestTakeover()
        try test.addFolder("library/Hauptstra\u{DF}e", .notIndexed)
        test.add("library/Hauptstra\u{DF}e/a.jpg")
        let base = test.addSmartAlbum("Base", [rule("filePath", "contains", "strasse")])
        let user = test.addSmartAlbum("User", [rule("album", "is", Int(base))]), changed = test.addSmartAlbum("Changed", [rule("label", "is", "red")])
        let first = try test.run()
        #expect(try first.collection(base).hasNothingCompared && first.collection(user).hasNothingCompared)
        try test.putInPlace(first)
        try test.addItem("library/Hauptstra\u{DF}e/a.jpg")
        // One that he did change, for comparison.
        _ = try test.open().changeSmartCollection(
            #require(first.collection(changed).id), to: CollectionName("Changed"), movingTo: nil, rules: RuleTree(.label(nil)))
        let run = try test.run(), path = "library/Hauptstra\u{DF}e/a.jpg"
        for album in [base, user] { #expect(try run.collection(album).differences == [difference(.wrongTranslation, more: 1, path)]) }
        #expect(try run.collection(changed).differences == [difference(.otherRules, more: 1, path)])
        #expect(run.report.text.contains("1 more: THE RULES IN CHIDORI ARE WRONG for them"))
        // Nothing is left of what was made to find out.
        #expect(try run.collections() == first.collections())
    }

    /// To LightCraft, these are two texts.
    @Test func aRuleWhoseAccentsAreStoredInAnotherWayHasChanged() throws {
        let test = try TestTakeover()
        try add("tea.jpg", to: test, keywords: ["Caf\u{E9}"])
        let album = test.addSmartAlbum([rule("keywords", "is", "Caf\u{E9}")])
        try test.putInPlace(test.run())
        #expect(try test.run().collection(album).changes == [])
        test.albums[0].filter = MadeUpAlbum.filter(["ruleSet": ["match": "all", "rules": [rule("keywords", "is", "Cafe\u{301}")]]])
        #expect(try test.run().collection(album).changes == [.rules])
    }

    @Test func aSecondRunSaysWhatHasChangedInLightCraft() throws {
        let test = try TestTakeover()
        try add("red.jpg", to: test, label: .red)
        try add("blue.jpg", to: test, label: .blue)
        let red = [rule("label", "is", "red")], trips = test.addAlbumFolder("Trips")
        let same = test.addSmartAlbum("Same", red), rules = test.addSmartAlbum("Rules", red), name = test.addSmartAlbum("Name", in: trips, red)
        let gone = test.addSmartAlbum("Gone", in: trips, red), unknown = test.addSmartAlbum("Unknown", red)
        let user = test.addSmartAlbum("User", [rule("album", "is", Int(rules))])
        try test.putInPlace(test.run())
        func change(_ album: UInt64, _ body: (inout MadeUpAlbum) -> Void) throws {
            body(&test.albums[try #require(test.albums.firstIndex { $0.id == album })])
        }
        func filter(_ rule: [String: Any]) -> [String: Any] { MadeUpAlbum.filter(["ruleSet": ["match": "all", "rules": [rule]]]) }
        try change(rules) { $0.filter = filter(rule("label", "is", "blue")) }
        try change(name) { $0.name = "Other name" }
        try change(unknown) { $0.filter = filter(rule("rating", "gte", 3)) }
        // The same, only written down in another way.
        try change(same) { $0.filter?["flags"] = [] as [String] }
        test.albums.removeAll { $0.id == gone }
        let new = test.addSmartAlbum("New", [rule("album", "is", Int(rules))]), usesUnknown = test.addSmartAlbum("Uses", [rule("album", "is", Int(unknown))])

        let run = try test.run()
        func state(_ album: UInt64) throws -> TakeoverReport.Collection.State { try run.collection(album).state }
        #expect(try run.collection(same).changes.isEmpty && run.collection(user).changes.isEmpty)
        #expect(try run.collection(rules).changes == [.rules] && run.collection(name).changes == [.place])
        #expect(try run.collection(unknown).changes == [.rules] && !run.collection(unknown).isCompared)
        #expect(try state(gone) == .removedInLightCraft && run.collection(gone).path == ["Trips", "Gone"])
        // What was taken stays, and a new one can't use it if that would find other photos.
        #expect(try run.collections().count == 6)
        let others = [difference(.otherRules, more: 1, fewer: 1, "library/red.jpg", "library/blue.jpg")]
        #expect(try run.collection(rules).differences == others && run.collection(user).differences == others)
        #expect(try run.collection(new).reasons == [.findsOthers(more: 1, fewer: 1, paths: ["library/red.jpg", "library/blue.jpg"])])
        #expect(try run.collection(usesUnknown).reasons == [.notComparable])
        for line in [
            "Rules — taken by an earlier run, with OTHER RULES in LightCraft since\n",
            "Trips > Other name — taken by an earlier run, as Trips > Name, renamed or moved in LightCraft since\n",
            "Trips > Gone — taken by an earlier run, DELETED in LightCraft since\n",
            "Unknown — taken by an earlier run, with OTHER RULES in LightCraft since, not compared,",
        ] { #expect(run.report.text.contains(line), "\(line)") }
    }

    /// Photos that chidori indexes later can differ too.
    @Test func collectionsOfAnEarlierRunAreComparedAgain() throws {
        let test = try TestTakeover()
        let album = test.addSmartAlbum([rule("keywords", "isEmpty")])
        test.add("library/later.xyz", keywords: ["Family"])
        let first = try test.run()
        #expect(try first.collection(album).differences.isEmpty)
        try test.putInPlace(first)
        try test.addItem("library/later.xyz", kind: .unsupported)
        let run = try test.run()
        #expect(try run.collection(album).state == .takenBefore)
        #expect(try run.collection(album).differences == [difference(.unsupported, more: 1, "library/later.xyz")])
        #expect(run.report.text.contains("of earlier runs that find other photos by now\n  Smart — taken by an earlier run\n"))
    }

    /// He has deleted the keyword in chidori since. The run goes on with everything else.
    @Test func aCollectionWithADeletedKeywordCannotBeUsed() throws {
        let test = try TestTakeover()
        test.listed = ["Family"]
        let family = test.addSmartAlbum("Family", [rule("keywords", "is", "family")])
        try test.putInPlace(test.run())
        try test.change { try $0.execute(sql: "DELETE FROM keywords") }
        let user = test.addSmartAlbum("User", [rule("album", "is", Int(family))])
        let run = try test.run()
        #expect(try run.collection(user).reasons == [.usesBroken])
        #expect(try run.collection(family).state == .takenBefore && !run.collection(family).isCompared)
    }
}

/// Every day, and the times around midnight, before and after 1970.
@Test func aCaptureTimeIsWrittenAsLightCraftDoes() throws {
    let wrong = (-200_000...100_000 as ClosedRange<Int64>).map { $0 * 86_400 + ($0 & 1 == 0 ? 0 : 86_399) }
        .filter { secondsOfCapture(captureText($0 * 1_000)) != $0 }
    #expect(wrong.isEmpty)
    #expect(captureText(try milliseconds("2020-02-29T23:59:59")) == "2020-02-29T23:59:59")
    #expect(captureText(-1) == "1969-12-31T23:59:59.999" && captureText(1_050) == "1970-01-01T00:00:01.050")
}
