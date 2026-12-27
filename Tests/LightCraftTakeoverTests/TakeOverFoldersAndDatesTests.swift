// Covers no feature file: the takeover from LightCraft isn't part of the app (#470).
import ChidoriDomain
import ChidoriPersistence
import Foundation
import GRDB
import Testing
@testable import LightCraftTakeover

@Suite struct TakeOverFoldersAndDatesTests {
    // MARK: - Labels of folders

    private func result(_ path: String, _ run: TestTakeover.Run) -> TakeoverReport.FolderLabel.Result? {
        run.report.folderLabels.first { $0.path == TestTakeover.volume + path }?.result
    }

    @Test func aFolderWithoutALabelGetsTheOneFromLightCraft() throws {
        let test = try TestTakeover()
        let ids = Dictionary(uniqueKeysWithValues: try ["Rome", "same", "other", "gone", "plain"].map {
            ($0, try test.addFolder("library/" + $0, $0 == "gone" ? .stale : .indexed, isMissing: $0 == "gone"))
        })
        do {
            let catalog = try test.open()
            for (name, label) in [("same", Label.red), ("other", .green), ("plain", .purple)] {
                _ = try catalog.setFolderColorLabel(folderID: #require(ids[name]), label: label)
            }
        }
        test.folderLabels = [
            "/Volumes/photos/library/rome": .blue, "/Volumes/photos/library/same": .red, "/Volumes/photos/library/other": .red,
            "/Volumes/photos/library/gone": .yellow, "/Volumes/photos/library/later": .red, "/Volumes/photos/elsewhere": .red,
            "/Volumes/disk/library/Rome": .red, "/Volumes/photos/library": .green,
        ]
        let run = try test.run()
        #expect(try run.folderLabels() == [
            "library": .green, "library/Rome": .blue, "library/same": .red, "library/other": .green, "library/gone": .yellow,
            "library/plain": .purple,
        ])
        #expect(run.report.folderLabels.map(\.path) == test.folderLabels.map(\.key).sorted())
        #expect(["library/rome", "library/same", "library/other", "library/gone", "library/later", "elsewhere"].map { result($0, run) } == [
            .given, .alreadyThere, .otherLabel(.green), .given, .unknownFolder, .outsideRoot,
        ])
        #expect(run.report.folderLabels.first { $0.path == "/Volumes/disk/library/Rome" }?.result == .outsideRoot)
        #expect(run.report.text.contains("/Volumes/photos/library/other, red: not given, because it is green in chidori\n"))
    }

    @Test func aFolderThatLightCraftHasTwiceGetsALabelOnlyIfBothAgree() throws {
        let test = try TestTakeover()
        for folder in ["a", "b", "two"] { try test.addFolder("library/" + folder) }
        try test.change { try $0.execute(sql: "UPDATE folders SET other_name = 'TWO' WHERE display_name = 'two'") }
        test.mountPoints = ["/Volumes/photos", "/Volumes/photos-1"]
        test.folderLabels = [
            "/Volumes/photos/library/a": .red, "/Volumes/photos-1/library/a": .red,
            "/Volumes/photos/library/b": .red, "/Volumes/photos-1/library/b": .blue,
            "/Volumes/photos/library/two": .red, "/Volumes/photos/library/TWO": .blue,
        ]
        let run = try test.run()
        #expect(try run.folderLabels() == ["library/a": .red, "library/two": .red])
        #expect(result("library/b", run) == .severalLabels && result("library/TWO", run) == .secondName)
        // Two folders of chidori, by three names.
        #expect(run.report.text.contains("  2 labels of folders (0 were there already)\n"))
    }

    @Test func aSecondRunLeavesLabelsOfFoldersAloneThatWereDecidedAndGivesTheOthers() throws {
        let test = try TestTakeover()
        for folder in ["removed", "changed", "own"] { try test.addFolder("library/" + folder) }
        try test.change { try $0.execute(sql: "UPDATE folders SET color_label = 'green' WHERE display_name = 'own'") }
        test.folderLabels = [
            "/Volumes/photos/library/removed": .red, "/Volumes/photos/library/changed": .red, "/Volumes/photos/library/own": .red,
            "/Volumes/photos/library/later": .red,
        ]
        try test.putInPlace(test.run())
        try test.change { try $0.execute(sql: """
            UPDATE folders SET color_label = NULL WHERE display_name IN ('removed', 'own');
            UPDATE folders SET color_label = 'blue' WHERE display_name = 'changed'
            """) }
        try test.addFolder("library/later")
        let run = try test.run()
        #expect(try run.folderLabels() == ["library/changed": .blue, "library/later": .red])
        #expect(["removed", "changed", "own", "later"].map { result("library/" + $0, run) } == [.takenBefore, .takenBefore, .takenBefore, .given])
        try test.putInPlace(run)
        try test.change { try $0.execute(sql: "UPDATE folders SET color_label = NULL") }
        #expect(try test.run().folderLabels() == [:])
    }

    // MARK: - Date Added

    @Test func theDateOfImportBecomesDateAdded() throws {
        let test = try TestTakeover()
        try test.addFolder("library/new")
        let paths = ["library/plain.jpg", "library/2.jpg", "library/file.cr2", "library/browsed.jpg", "library/own.jpg", "library/new/moved.jpg"]
        let items = try paths.map { try test.addItem($0, kind: $0.hasSuffix("cr2") ? .unsupported : .photo) }
        func add(_ path: String, _ imported: String, isBrowsed: Bool = false, copyOf: UInt64? = nil) {
            test.add(path, isBrowsed: isBrowsed, copyOf: copyOf)
            test.photos[test.photos.count - 1].imported = imported
        }
        // It has nothing else to take.
        add("library/plain.jpg", "2024-02-29T23:59:59")
        // Imported twice, so the first time counts.
        add("library/2.jpg", "2025-05-05T05:05:05")
        add("library/2.JPG", "2025-01-01T00:00:00")
        add("library/2.jpg", "2020-01-01T00:00:00", isBrowsed: true)
        add("library/file.cr2", "2025-06-01T00:00:00")
        // It was never imported.
        add("library/browsed.jpg", "2020-01-01T00:00:00", isBrowsed: true)
        add("library/moved.jpg", "2025-07-01T00:00:00")
        let run = try test.run()
        var expected = [
            items[0]: try milliseconds("2024-02-29T23:59:59"), items[1]: try milliseconds("2025-01-01T00:00:00"),
            items[2]: try milliseconds("2025-06-01T00:00:00"), items[3]: 1, items[4]: 1, items[5]: 1,
        ]
        #expect(try run.datesAdded() == expected)
        #expect(run.report.datesAdded == .init(given: 3, alreadyThere: 0))
        test.includesMoved = true
        expected[items[5]] = try milliseconds("2025-07-01T00:00:00")
        let second = try test.run()
        #expect(try second.datesAdded() == expected)
        // Sorting is what the date is for.
        #expect(try CatalogDatabase(path: second.after.path).mediaItemIDs(inFolder: 1, sortedBy: .dateAdded).prefix(3) == [items[2], items[1], items[0]])

        // Again, it changes nothing.
        try test.putInPlace(second)
        #expect(try test.run().report.datesAdded == .init(given: 0, alreadyThere: 4))
    }

    /// What he deleted in LightCraft says nothing about the one that he sees there.
    @Test func ofAPhotoThatWasImportedTwiceTheVisibleRecordCounts() throws {
        let test = try TestTakeover()
        func add(_ name: String, _ imported: String, isDeleted: Bool) {
            test.add("library/" + name, isDeleted: isDeleted)
            test.photos[test.photos.count - 1].imported = imported
        }
        let items = try ["a.jpg", "b.jpg"].map { try test.addItem("library/" + $0) }
        add("a.jpg", "2024-01-01T00:00:00", isDeleted: true)
        add("a.jpg", "2025-05-05T05:05:05", isDeleted: false)
        add("b.jpg", "2025-06-01T00:00:00", isDeleted: true)
        add("b.jpg", "2024-06-01T00:00:00", isDeleted: true)
        #expect(try test.run().datesAdded() == [items[0]: milliseconds("2025-05-05T05:05:05"), items[1]: milliseconds("2024-06-01T00:00:00")])
    }

    // MARK: - Starting clean

    /// What the maintainer added while he tried things out: something of every kind, and things that need each other.
    private func addTrials(_ test: TestTakeover, to item: Int64) throws {
        try test.give(item, [["Trial", "Deeper"], ["Rome"]])
        let catalog = try test.open()
        _ = try catalog.setLabelName(LabelName("Mine"), for: .green)
        _ = try catalog.setMediaItemColorLabels(catalog.mediaItems(ids: [item]), label: .green)
        _ = try catalog.setMediaItemRatings(catalog.mediaItems(ids: [item]), rating: .stars(.three))
        _ = try catalog.setFolderColorLabel(folderID: 1, label: .green)
        let outer = try catalog.createCollectionFolder(named: CollectionName("Trips"), inFolder: nil).id
        let inner = try catalog.createCollectionFolder(named: CollectionName("Old"), inFolder: outer).id
        let used = try catalog.createSmartCollection(named: CollectionName("Used"), rules: RuleTree(.rejected), inFolder: inner).id
        let user = try catalog.createSmartCollection(named: CollectionName("User"), rules: RuleTree(.collection(used)), inFolder: nil).id
        _ = try catalog.createSmartCollection(named: CollectionName("Last"), rules: RuleTree(.collection(user)), inFolder: outer)
    }

    @Test func startingCleanRemovesWhatWasAddedInChidoriFirst() throws {
        let test = try TestTakeover()
        let item = try test.addItem("library/1.jpg"), other = try test.addItem("library/2.jpg", label: .red, rating: -1)
        test.add("library/1.jpg", keywords: ["Places|Rome"], label: .blue, flag: .reject)
        try addTrials(test, to: item)
        test.folderLabels = ["/Volumes/photos/library": .red]
        test.addSmartAlbum("Used", [rule("label", "is", "blue")])

        // Without the option, all of it stays.
        let careful = try test.run()
        #expect(careful.report.removed == nil)
        #expect(try careful.annotations()[item] == .init(label: .green, rating: 3, keywords: ["Trial|Deeper", "Rome", "Places|Rome"]))
        #expect(try careful.folderLabels() == ["library": .green] && careful.collections().count == 4)

        test.startsClean = true
        let run = try test.run()
        #expect(try run.annotations() == [item: .init(label: .blue, rating: -1, keywords: ["Places|Rome"]), other: .init()])
        #expect(try run.keywords() == ["Places", "Places|Rome"])
        #expect(try run.folderLabels() == ["library": .red])
        #expect(try run.collections().map(\.key) == ["Used"] && run.collectionFolders().isEmpty)
        // The names of the labels stay, and so does everything that indexing found.
        #expect(try CatalogDatabase(path: run.after.path).labelNames()[.green]?.text == "Mine")
        #expect(try TestTakeover.annotations(test.catalog)[item]?.label == .green)

        let removed = try #require(run.report.removed)
        #expect(removed.keywords == [
            .init(path: ["Rome"], photos: 1), .init(path: ["Trial"], photos: 0), .init(path: ["Trial", "Deeper"], photos: 1),
        ])
        #expect(Set(removed.collections) == [["Trips", "Old", "Used"], ["User"], ["Trips", "Last"]])
        #expect(Set(removed.collectionFolders) == [["Trips"], ["Trips", "Old"]])
        #expect(removed.folderLabels == [.init(path: "library", label: "green")])
        #expect(removed.labels == ["green": 1, "red": 1] && removed.starred == 1 && removed.rejected == 1)
        #expect(run.report.text.contains("Trial|Deeper — 1\n") && run.report.text.contains("  Trips > Old > Used\n"))
    }

    /// Everything that the first run gave is removed too, so nothing counts as taken before.
    @Test func startingCleanAfterAnEarlierRunTakesEverythingAnew() throws {
        let test = try TestTakeover()
        let item = try test.addItem("library/1.jpg")
        test.add("library/1.jpg", keywords: ["Places|Rome"], label: .blue)
        test.folderLabels = ["/Volumes/photos/library": .red]
        test.addSmartAlbum("Blue", in: test.addAlbumFolder("Colors"), [rule("label", "is", "blue")])
        let first = try test.run()
        try test.putInPlace(first)
        try test.change { try $0.execute(sql: "UPDATE media_items SET color_label = NULL; UPDATE folders SET color_label = NULL") }
        test.startsClean = true
        let second = try test.run()
        #expect(try second.annotations() == first.annotations() && second.annotations()[item]?.label == .blue)
        #expect(try second.folderLabels() == ["library": .red] && second.collections().map(\.key) == ["Colors/Blue"])
        #expect(second.report[.takenBefore].all == 0 && second.report.removed?.collections == [["Colors", "Blue"]])

        // And it is what later runs go on from.
        try test.putInPlace(second)
        test.startsClean = false
        #expect(try test.run().report[.takenBefore].all == 1)
    }
}
