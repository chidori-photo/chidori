// Covers no feature file: the takeover from LightCraft isn't part of the app (#470).
import ChidoriDomain
import ChidoriPersistence
import Foundation
import GRDB
import Testing
@testable import LightCraftTakeover

/// Names, folders, collections that use others, and running again.
@Suite struct TakeOverCollectionsTests {
    private let red = [rule("label", "is", "red")]

    private func usesOf(_ run: TestTakeover.Run, _ id: UInt64) throws -> CollectionRule {
        try CatalogDatabase(path: run.after.path).smartCollection(id: #require(run.collection(id).id)).rules.root
    }

    // MARK: - Folders and names

    @Test func collectionsKeepTheirFolders() throws {
        let test = try TestTakeover()
        let trips = test.addAlbumFolder("Trips"), italy = test.addAlbumFolder("Italy", in: trips), work = test.addAlbumFolder("Work")
        test.addSmartAlbum("Best", in: italy, red)
        // The same names in another place.
        test.addSmartAlbum("Italy", in: test.addAlbumFolder("Italy", in: work), red)
        test.addSmartAlbum("Best", red)
        // Nothing in them can be taken over.
        test.addAlbum("Print", in: test.addAlbumFolder("By hand"), photos: [])
        test.addSmartAlbum("Stars", in: test.addAlbumFolder("Refused", in: trips), [rule("rating", "gte", 3)])
        let run = try test.run()
        #expect(try Set(run.collections().keys) == ["Trips/Italy/Best", "Work/Italy/Italy", "Best"])
        #expect(try run.collectionFolders() == ["Trips", "Trips/Italy", "Work", "Work/Italy"])
        #expect(run.report.newCollectionFolders == 4)
        #expect(Set(run.report.collections.map(\.path)) == [["Trips", "Italy", "Best"], ["Work", "Italy", "Italy"], ["Best"], ["Trips", "Refused", "Stars"]])
        #expect(run.report.collections.filter { $0.state == .new }.allSatisfy { $0.chidoriPath == $0.path })
    }

    @Test func aTakenNameGetsANumber() throws {
        let test = try TestTakeover()
        do {
            let catalog = try test.open()
            _ = try catalog.createSmartCollection(named: CollectionName("Best"), rules: RuleTree(.rejected), inFolder: nil)
            _ = try catalog.createCollectionFolder(named: CollectionName("Trips"), inFolder: nil)
        }
        let trips = test.addAlbumFolder("trips")
        let best = test.addSmartAlbum("best", red)
        // LightCraft allows equal names in one folder.
        test.addSmartAlbum("Rome", in: trips, red)
        let second = test.addSmartAlbum("ROME", in: trips, red), spaces = test.addSmartAlbum(" A  B ", red)
        let unseen = test.addSmartAlbum("\u{200B}", red), inside = test.addSmartAlbum("Rome", in: test.addAlbumFolder(" "), red)
        let run = try test.run()
        #expect(try Set(run.collections().keys) == ["Best", "best 2", "trips 2/Rome", "trips 2/ROME 2", "A B"])
        #expect(try run.collectionFolders() == ["Trips", "trips 2"])
        #expect(try run.collection(best).chidoriPath == ["best 2"] && run.collection(second).chidoriPath == ["trips 2", "ROME 2"])
        #expect(try run.collection(spaces).chidoriPath == ["A B"])
        #expect(try run.collection(unseen).reasons == [.name] && run.collection(inside).reasons == [.name])
        #expect(run.report.text.contains("trips > ROME — 0 photos, new, as trips 2 > ROME 2"))
    }

    // MARK: - Collections that use others

    @Test func usedCollectionsComeFirst() async throws {
        let test = try TestTakeover()
        var items: [Label: Int64] = [:]
        for label in Label.allCases {
            items[label] = try test.addItem("library/\(label).jpg")
            test.add("library/\(label).jpg", label: label)
        }
        // LightCraft gives out IDs in the order in which he made them, not in which they are used.
        let top = test.addSmartAlbum("Top", [rule("album", "is", 2), rule("album", "isNot", "3")])
        let middle = test.addSmartAlbum("Middle", [rule("album", "isNot", 3.0), rule("label", "isNot", "blue")])
        let base = test.addSmartAlbum("Base", red)
        // What LightCraft used to call "isn't".
        let old = test.addSmartAlbum("Old", [rule("album", "gte", " 3.0 ")])
        let filtered = test.addSmartAlbum("Filtered", [rule("label", "isNot", "green")], filter: ["album": 2])
        let run = try test.run()
        let ids = try Dictionary(uniqueKeysWithValues: [top, middle, base, old, filtered].map { ($0, try #require(run.collection($0).id)) })
        #expect(try usesOf(run, top) == .all([.collection(#require(ids[middle])), .not(.collection(#require(ids[base])))]))
        func found(_ album: UInt64) async throws -> Set<Label> {
            let found = try await run.items(in: #require(ids[album]))
            return Set(items.filter { found.contains($0.value) }.keys)
        }
        #expect(try await found(base) == [.red])
        #expect(try await found(middle) == [.yellow, .green, .purple])
        #expect(try await found(top) == [.yellow, .green, .purple])
        #expect(try await found(old) == [.yellow, .green, .blue, .purple])
        #expect(try await found(filtered) == [.yellow, .purple])
    }

    @Test func aRefusedCollectionRefusesAllThatUseIt() throws {
        let test = try TestTakeover()
        let folder = test.addAlbumFolder("Trips")
        let last = test.addSmartAlbum("Last", [rule("label", "is", "red"), group("none", [rule("album", "is", 3)])])
        let next = test.addSmartAlbum("Next", in: folder, [rule("album", "isNot", 4)])
        let refused = test.addSmartAlbum("Stars", in: folder, [rule("rating", "gte", 3)])
        let other = test.addSmartAlbum("Other", red)
        let run = try test.run()
        #expect(try run.collection(refused).reasons == [.field("rating")])
        #expect(try run.collection(next).reasons == [.usesRefused(["Trips", "Stars"])])
        #expect(try run.collection(last).reasons == [.usesRefused(["Trips", "Next"])])
        #expect(try run.collection(other).state == .new)
        #expect(try Set(run.collections().keys) == ["Other"])
        #expect(run.report.text.contains("Trips > Next: it uses “Trips > Stars”, which is refused"))
    }

    @Test func aRuleNeedsASmartCollectionThatIsThere() throws {
        let test = try TestTakeover()
        let photo = test.add("library/1.jpg")
        let normal = test.addAlbum("By hand", photos: [photo]), folder = test.addAlbumFolder("Folder")
        func uses(_ value: Any, _ op: String = "is") -> UInt64 { test.addSmartAlbum([rule("album", op, value)]) }
        let good = test.addSmartAlbum(red)
        let cases: [(UInt64, CollectionRefusal)] = [
            (uses(normal), .usesNormal(["By hand"])), (uses(folder, "isNot"), .usesFolder(["Folder"])), (uses(99, "isNot"), .usesDeleted(99)),
            (uses("x"), .value(field: "album", "x")), (uses("0x1"), .value(field: "album", "0x1")), (uses(1.5), .value(field: "album", "1.5")), (uses(-1), .value(field: "album", "-1")),
            (uses("9007199254740993"), .value(field: "album", "9007199254740993")),
            // The number after this one can't be told apart from it.
            (uses(9_007_199_254_740_992), .value(field: "album", "9007199254740992")),
            (uses([1, 2], "between"), .value(field: "album", "[1, 2]")), (uses(good, "contains"), .comparison(field: "album", "contains")),
        ]
        let run = try test.run()
        for (album, reason) in cases { #expect(try run.collection(album).reasons == [reason]) }
        #expect(run.report.normalCollections == 1)
    }

    /// LightCraft takes a folder that has rules, which only damage can cause, for a folder.
    @Test func aFolderWithRulesIsAFolder() throws {
        let test = try TestTakeover()
        let folder = test.addSmartAlbum("Both", red), user = test.addSmartAlbum("User", [rule("album", "is", 1)])
        test.albums[0].isFolder = true
        let run = try test.run()
        #expect(!run.report.collections.contains { $0.albumID == folder })
        #expect(try run.collection(user).reasons == [.usesFolder(["Both"])])
    }

    /// Those are empty in LightCraft, but not those that only use one of them.
    @Test func aLoopIsRefused() throws {
        let test = try TestTakeover()
        let itself = test.addSmartAlbum("Itself", [rule("label", "is", "red"), rule("album", "isNot", 1)])
        let one = test.addSmartAlbum("One", nil, filter: ["album": 3])
        let two = test.addSmartAlbum("Two", [group("any", [rule("album", "is", 2)])])
        let user = test.addSmartAlbum("User", [rule("album", "isNot", 2)])
        let run = try test.run()
        for album in [itself, one, two] { #expect(try run.collection(album).reasons == [.loop]) }
        #expect(try run.collection(user).reasons == [.usesRefused(["One"])])
    }

    /// chidori opens a collection with up to 99 others.
    @Test func aCollectionThatChidoriCannotOpenIsRefused() throws {
        let test = try TestTakeover()
        for number in 1...100 { test.addSmartAlbum("\(number)", red) }
        let trips = test.addAlbumFolder("Trips"), kept = test.addAlbumFolder("Kept", in: trips), deeper = test.addAlbumFolder("Deeper", in: kept)
        test.addSmartAlbum("Fits", in: kept, match: "any", (1...99).map { rule("album", "is", $0) })
        let large = test.addSmartAlbum("Large", in: deeper, match: "any", (1...100).map { rule("album", "is", $0) })
        let user = test.addSmartAlbum("User", [rule("album", "is", large)])
        let run = try test.run()
        #expect(run.report.collections.count { $0.state == .new } == 101)
        #expect(try run.collection(large).reasons == [.tooLarge] && run.collection(user).reasons == [.usesRefused(["Trips", "Kept", "Deeper", "Large"])])
        #expect(try run.collections().count == 101)
        // Nothing is left of it, and a later run doesn't look for the folder either.
        #expect(try run.collectionFolders() == ["Trips", "Trips/Kept"])
        #expect(run.report.newCollectionFolders == 2)
        try test.putInPlace(run)
        let small = test.addSmartAlbum("Small", in: deeper, red)
        #expect(try test.run().collection(small).chidoriPath == ["Trips", "Kept", "Deeper", "Small"])
    }

    /// LightCraft takes the 33rd in a row for empty.
    @Test func aRowOfMoreThan32CollectionsIsRefused() throws {
        let test = try TestTakeover()
        test.addSmartAlbum("1", red)
        for number in 2...34 { test.addSmartAlbum("\(number)", [rule("album", "is", number - 1)]) }
        let run = try test.run()
        #expect(try run.collections().count == 32)
        for album in [33, 34] as [UInt64] { #expect(try run.collection(album).reasons == [.tooDeep]) }
    }

    // MARK: - Running again

    @Test func aSecondRunLeavesCollectionsAsTheyAreInChidori() throws {
        let test = try TestTakeover()
        let trips = test.addAlbumFolder("Trips"), gone = test.addAlbumFolder("Gone")
        let changed = test.addSmartAlbum("Changed", in: trips, red), deleted = test.addSmartAlbum("Deleted", red)
        let kept = test.addSmartAlbum("Kept", red), inside = test.addSmartAlbum("Inside", in: gone, red)
        let later = test.addSmartAlbum("Later", in: trips, [rule("filePath", "contains", "/Volumes/photos/library/later/")])
        let first = try test.run()
        #expect(try first.collection(later).reasons == [.unknownFolder("/Volumes/photos/library/later/")])
        try test.putInPlace(first)
        #expect(try test.run().collections() == first.collections())

        try test.addFolder("library/later")
        do {
            let catalog = try test.open()
            _ = try catalog.changeSmartCollection(#require(first.collection(changed).id), to: CollectionName("Mine"), movingTo: nil, rules: RuleTree(.rejected))
            try catalog.deleteSmartCollection(#require(first.collection(deleted).id))
            let tree = try catalog.collectionTree()
            for folder in tree.folders {
                if folder.name?.text == "Trips" { try catalog.renameCollectionFolder(folder.id, to: CollectionName("Journeys")) }
                if folder.name?.text == "Gone" { try catalog.deleteCollectionFolder(folder.id, expecting: tree.contents(of: folder.id)) }
            }
        }
        let new = test.addSmartAlbum("New", in: trips, [rule("album", "is", Int(changed)), rule("album", "isNot", Int(kept))])
        let usesDeleted = test.addSmartAlbum("Uses deleted", [rule("album", "is", Int(deleted))])
        let newInGone = test.addSmartAlbum("New", in: test.addAlbumFolder("Deeper", in: gone), red)
        let second = try test.run()
        #expect(try Set(second.collections().keys) == ["Journeys/Mine", "Kept", "Journeys/Later", "Journeys/New"])
        #expect(try second.collectionFolders() == ["Journeys"])
        #expect(try CatalogDatabase(path: second.after.path).smartCollection(id: #require(first.collection(changed).id)).rules.root == .rejected)
        #expect(try usesOf(second, new) == .all([
            .collection(#require(first.collection(changed).id)), .not(.collection(#require(first.collection(kept).id))),
        ]))
        #expect(try second.collection(changed).state == .takenBefore && second.collection(changed).chidoriPath == ["Journeys", "Mine"])
        #expect(try [deleted, inside].allSatisfy { try second.collection($0).state == .removedInChidori })
        #expect(try second.collection(usesDeleted).reasons == [.usesRemoved(["Deleted"])])
        #expect(try second.collection(newInGone).reasons == [.folderRemoved])

        try test.putInPlace(second)
        #expect(try test.run().collections() == second.collections())
    }

    /// LightCraft finds "Places|Rome" by the name of its parent, which it no longer has in chidori.
    @Test func aKeywordThatWasMovedInChidoriIsNamedByItself() throws {
        let test = try TestTakeover()
        test.listed = ["Places|Rome", "Places|Paris"]
        try test.putInPlace(test.run())
        try test.change { try $0.execute(sql: "UPDATE keywords SET parent_id = NULL WHERE name = 'Rome'") }
        let album = test.addSmartAlbum([rule("keywords", "contains", "place")])
        #expect(try test.run().collection(album).keywordRules.map { $0.keywords.map(\.path) } == [[["Places"], ["Places", "Rome"]]])
    }

    // MARK: - The report

    @Test func theReportCountsWhatChidoriHasNoPlaceFor() throws {
        let test = try TestTakeover()
        let photo = test.add("library/1.jpg")
        test.addAlbum("By hand", photos: [photo])
        test.addAlbumFolder("Folder")
        test.addSmartAlbum("Smart", red)
        test.albums[0].cover = photo
        test.albums[1].order = 0
        test.albums[2].order = 1
        let report = try test.run().report
        #expect(report.normalCollections == 1 && report.covers == 1 && report.orderedByHand == 2)
        for line in ["1 collections that photos were put in by hand", "1 covers of collections", "2 collections or folders ordered by hand"] {
            #expect(report.text.contains(line))
        }
    }

    /// Those that LightCraft itself has made.
    @Test func theCollectionsOfARealLibraryAreTakenOver() throws {
        let test = try TestTakeover(), files = try TestLibrary(.snapshot)
        try test.leaveOut("Cafe\u{301}")
        let (folder, report) = try Takeover(library: files.library, catalog: test.catalog, folder: test.folder, mountPoints: ["/tmp"])
            .run(openPrograms: { [] })
        let run = TestTakeover.Run(folder: folder, report: report)
        #expect(try Set(run.collections().keys) == ["Projects/Rejected or red", "In Italy"])
        let tree = try CatalogDatabase(path: run.after.path).keywordTree()
        let italy = try #require(tree.keywords.first { $0.name.text == "Italy" }).id
        let romes = tree.keywords.filter { $0.name.text == "Rome" }.map { CollectionRule.keyword($0.id, includesNested: true) }
        try #require(romes.count == 2)
        #expect(try usesOf(run, 5) == .all([.keyword(italy, includesNested: true), .any([.label(.red), .label(.blue)])]))
        guard case .any(let rules) = try usesOf(run, 4), rules.count == 3, case .not(.any(let keywords)) = rules[2] else {
            Issue.record("Other rules")
            return
        }
        #expect(rules.prefix(2) == [.rejected, .label(.red)])
        guard case .any(let found) = keywords.first else {
            Issue.record("Other keywords")
            return
        }
        #expect(Set(found) == Set(romes))
        #expect(report.normalCollections == 1 && report.covers == 1 && report.orderedByHand == 3)
    }

    /// They were made or changed in the log, with rules that chidori doesn't have.
    @Test func theCollectionsInTheLogOfARealLibraryAreRefused() throws {
        let test = try TestTakeover(), files = try TestLibrary(.log)
        let (folder, report) = try Takeover(library: files.library, catalog: test.catalog, folder: test.folder, mountPoints: ["/tmp"])
            .run(openPrograms: { [] })
        let run = TestTakeover.Run(folder: folder, report: report)
        #expect(try run.collection(3).reasons == [.field("truncated"), .usesNormal(["Old", "Rome"])])
        #expect(try run.collection(6).reasons == [.filter("keywords")])
    }
}
