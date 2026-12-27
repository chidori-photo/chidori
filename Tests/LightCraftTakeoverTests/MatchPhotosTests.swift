// Covers no feature file: the takeover from LightCraft isn't part of the app (#470).
import ChidoriDomain
import Foundation
import Testing
@testable import LightCraftTakeover

@Suite struct MatchPhotosTests {
    /// Everything that a photo can bring along, so that a wrong match shows in all of it.
    private func addRejected(_ test: TestTakeover, _ path: String, size: UInt64 = 1_000, _ width: UInt32 = 40, _ height: UInt32 = 30,
                             captured: String? = nil, _ keyword: String = "Rome") {
        test.add(path, size: size, width, height, captured: captured, keywords: [keyword], label: .red, flag: .reject)
    }
    private let everything = Annotations(label: .red, rating: -1, keywords: ["Rome"])
    private let nothing = Annotations()

    @Test func aPhotoIsFoundInAnyCaseAndWithAnyFormOfAccents() throws {
        let test = try TestTakeover()
        try test.addFolder("library/Caf\u{E9}")
        let item = try test.addItem("library/Caf\u{E9}/Se\u{F1}or.JPG")
        addRejected(test, "/volumes/Photos/LIBRARY/cafe\u{301}/sen\u{303}or.jpg")
        let run = try test.run()
        #expect(try run.annotations() == [item: everything])
        #expect(run.report[.found] == .init(all: 1, withSomething: 1))
    }

    @Test func eachReasonWhyAPhotoIsNotFoundIsCounted() throws {
        let test = try TestTakeover()
        try test.addFolder("library/new", .notIndexed, knowsSubfolders: false)
        try test.addFolder("library/old", .stale)
        try test.addItem("library/size.jpg", size: 999)
        try test.addItem("library/pixels.jpg", 41, 30)
        try test.addItem("library/unknown.jpg", size: 0)
        try test.addItem("library/two.jpg", isMissing: true)
        try test.addItem("library/two.jpg", isMissing: true)
        try test.addItem("library/spelling.jpg", otherName: "SPELLING.jpg")
        let paths: [(PhotoResult, String)] = [
            (.gone, "library/gone.jpg"), (.gone, "library/no such folder/a/1.jpg"), (.otherSize, "library/size.jpg"),
            (.otherPixels, "library/pixels.jpg"), (.severalMissing, "library/two.jpg"), (.secondSpelling, "library/spelling.jpg"),
            (.notIndexed, "library/new/1.jpg"), (.notIndexed, "library/new/deeper/1.jpg"), (.notIndexed, "library/old/1.jpg"),
            (.outsideRoot, "other/1.jpg"), (.outsideRoot, "library 2/1.jpg"), (.outsideRoot, "1.jpg"),
            (.otherVolume, "/Volumes/photos 2/library/1.jpg"), (.otherVolume, "/Users/me/1.jpg"),
            (.noPath, "library/../library/size.jpg"), (.noPath, "library/"),
        ]
        for (_, path) in paths { addRejected(test, path) }
        addRejected(test, "library/unknown.jpg", size: 0)
        let run = try test.run()

        var expected = Dictionary(grouping: paths, by: \.0.rawValue)
            .mapValues { TakeoverReport.PhotoCount(all: $0.count, withSomething: $0.count) }
        expected["unknownSize"] = .init(all: 1, withSomething: 1)
        #expect(run.report.results == expected)
        #expect(try run.annotations().values.allSatisfy { $0 == nothing })
        // The keyword is there all the same.
        #expect(try run.keywords() == ["Rome"])
    }

    @Test func pixelsMayBeTurnedOrUnknown() throws {
        let test = try TestTakeover()
        let turned = try test.addItem("library/turned.jpg", 30, 40)
        let unread = try test.addItem("library/unread.jpg", nil, nil)
        let unknown = try test.addItem("library/unknown.jpg")
        let other = try test.addItem("library/other.jpg", 40, 31)
        addRejected(test, "library/turned.jpg")
        addRejected(test, "library/unread.jpg")
        addRejected(test, "library/unknown.jpg", 0, 0)
        addRejected(test, "library/other.jpg")
        let found = try test.run().annotations()
        #expect(found == [turned: everything, unread: everything, unknown: everything, other: nothing])
    }

    @Test func aMissingItemStandsForItsOldPhoto() throws {
        let test = try TestTakeover()
        // Another photo took the place of the one that LightCraft knows.
        let old = try test.addItem("library/a.jpg", size: 1_000, isMissing: true)
        let new = try test.addItem("library/a.jpg", size: 2_000)
        // If the present one fits, it is the one.
        let gone = try test.addItem("library/b.jpg", isMissing: true)
        let present = try test.addItem("library/b.jpg")
        // Of two missing ones, the pixels tell which.
        let first = try test.addItem("library/c.jpg", isMissing: true)
        let second = try test.addItem("library/c.jpg", 50, 50, isMissing: true)
        for name in ["a", "b", "c"] { addRejected(test, "library/\(name).jpg") }
        let run = try test.run()
        #expect(try run.annotations() == [
            old: everything, new: nothing, gone: nothing, present: everything, first: everything, second: nothing,
        ])
        #expect(run.report.missing == 2)
    }

    @Test func oneVolumeCanHaveHadSeveralMountPoints() throws {
        let test = try TestTakeover()
        let item = try test.addItem("library/1.jpg")
        test.add("/Volumes/photos/library/1.jpg", keywords: ["Rome"])
        test.add("/Volumes/photos-1/library/1.jpg", keywords: ["Paris"])
        #expect(try test.run().annotations()[item]?.keywords == ["Rome"])
        test.mountPoints = ["/Volumes/photos", "/Volumes/photos-1/"]
        #expect(try test.run().annotations()[item]?.keywords == ["Rome", "Paris"])
        test.mountPoints = ["Volumes/photos"]
        #expect(refusal { try test.run() } == .invalidMountPoint("Volumes/photos"))
    }

    /// chidori has only one of the two folders. The other one can have other photos.
    @Test func belowAFolderWithTwoNamesOnlyTheSameOneIsTaken() throws {
        let test = try TestTakeover()
        try test.addFolder("library/rome")
        try test.addFolder("library/rome/forum")
        try test.addFolder("library/romeo")
        try test.change { try $0.execute(sql: "UPDATE folders SET other_name = 'ROME' WHERE canonical_key = 'library/rome'") }
        let same = try test.addItem("library/rome/1.jpg"), deeper = try test.addItem("library/rome/forum/2.jpg")
        try test.addItem("library/rome/3.jpg")
        try test.addItem("library/rome/4.jpg", otherName: "4.JPG")
        try test.addItem("library/rome/moved.jpg")
        let other = try test.addItem("library/romeo/1.jpg")
        for path in ["rome/1.jpg", "rome/FORUM/2.jpg", "Rome/3.jpg", "ROME/new/5.jpg", "rome/4.jpg", "romeo/1.jpg", "moved.jpg"] { addRejected(test, "library/" + path) }
        test.includesMoved = true
        let run = try test.run()
        #expect(try run.annotations().filter { $0.value != nothing } == [same: everything, deeper: everything, other: everything])
        #expect(run.report[.secondSpelling].all == 3 && run.report[.ambiguous].all == 1)
        let volume = TestTakeover.volume + "library/"
        #expect(run.report.respelledFolders == [
            .init(path: volume + "ROME/new", chidoriPath: nil, spelling: .otherOfTwo, photos: 1),
            .init(path: volume + "Rome", chidoriPath: "library/rome", spelling: .otherOfTwo, photos: 1),
            .init(path: volume + "rome", chidoriPath: "library/rome", spelling: .sameOfTwo, photos: 2),
            .init(path: volume + "rome/FORUM", chidoriPath: "library/rome/forum", spelling: .sameOfTwo, photos: 1),
        ])
        #expect(run.report.text.contains("library/Rome → library/rome — 1\n"))
    }

    /// To Swift's `==`, the two names are the same text. Whichever photo comes first, each has to get the
    /// answer for its own.
    @Test(arguments: ["caf\u{E9}", " \u{304C}\u{5C71}", "\u{AC01}\u{F07C}", "\u{439}", "\u{FF21}\u{3071}\u{1F469}\u{200D}\u{1F4BB}"], [false, true])
    func aSecondNameThatLooksTheSameIsAnotherOne(_ name: String, _ otherFirst: Bool) throws {
        let test = try TestTakeover(), other = name.decomposedStringWithCanonicalMapping
        try #require(!name.unicodeScalars.elementsEqual(other.unicodeScalars))
        try test.addFolder("library/" + name)
        try test.change { try $0.execute(sql: "UPDATE folders SET other_name = ? WHERE id = 2", arguments: [other]) }
        let own = try test.addItem("library/\(name)/own.jpg")
        try test.addItem("library/\(name)/other.jpg")
        let photos = [(name, "own"), (other, "other")]
        for (folder, file) in otherFirst ? photos.reversed() : photos { addRejected(test, "library/\(folder)/\(file).jpg") }
        let run = try test.run()
        #expect(try run.annotations().filter { $0.value != nothing } == [own: everything])
        #expect(run.report[.found].all == 1 && run.report[.secondSpelling].all == 1)
        #expect(run.report.respelledFolders.map(\.spelling.rawValue).sorted() == ["otherOfTwo", "sameOfTwo"])
        #expect(run.report.respelledFolders.allSatisfy { $0.photos == 1 })
        #expect(run.report.text.contains("with the same letters stored in another way"))
    }

    /// Both programs use the same name for the folder with two, so chidori would have the one inside it if it had
    /// looked there.
    @Test func aFolderInsideOneWithTwoNamesCanBeOneThatIsNotIndexedYet() throws {
        let test = try TestTakeover()
        try test.addFolder("library/rome", .stale)
        try test.change { try $0.execute(sql: "UPDATE folders SET other_name = 'ROME' WHERE id = 2") }
        for path in ["rome/new/1.jpg", "ROME/new/2.jpg"] { addRejected(test, "library/" + path) }
        test.folderLabels = ["/Volumes/photos/library/rome/new": .red, "/Volumes/photos/library/ROME/new": .red]
        var report = try test.run().report
        #expect(report[.notIndexed].all == 1 && report[.secondSpelling].all == 1)
        #expect(report.respelledFolders.map(\.path) == ["/Volumes/photos/library/ROME/new"])
        #expect(report.folderLabels.map(\.result) == [.secondName, .unknownFolder])
        // Now chidori knows everything that is in it, and this folder isn't.
        try test.change { try $0.execute(sql: "UPDATE folders SET index_state = 'indexed'") }
        report = try test.run().report
        #expect(report[.gone].all == 1 && report[.secondSpelling].all == 1)
    }

    @Test func foldersInAnotherCaseAreTakenAndListedApart() throws {
        let test = try TestTakeover()
        for folder in ["Rome", "Rome/Caf\u{E9}", "Paris"] { try test.addFolder("library/" + folder) }
        let paths = ["Rome/1.jpg", "Rome/2.jpg", "Rome/Caf\u{E9}/3.jpg", "Paris/4.jpg"]
        let items = try paths.map { try test.addItem("library/" + $0) }
        // Accents that are only stored in another way are nothing to look at.
        for path in ["library/ROME/1.jpg", "library/ROME/2.jpg", "library/Rome/Cafe\u{301}/3.jpg", "Library/Paris/4.jpg"] { addRejected(test, path) }
        let run = try test.run()
        #expect(try run.annotations() == Dictionary(uniqueKeysWithValues: items.map { ($0, everything) }))
        #expect(run.report.respelledFolders == [
            .init(path: "/Volumes/photos/Library/Paris", chidoriPath: "library/Paris", spelling: .otherCase, photos: 1),
            .init(path: "/Volumes/photos/library/ROME", chidoriPath: "library/Rome", spelling: .otherCase, photos: 2),
        ])
    }

    // MARK: - Moved photos

    private let noon = "2019-07-14T12:00:00"

    /// Runs twice: moved photos are listed both times, but taken only the second time.
    private func expectMoved(_ test: TestTakeover, to moved: [Int64], sourceLocation: SourceLocation = #_sourceLocation) throws {
        let before = try TestTakeover.annotations(test.catalog)
        test.includesMoved = false
        let trial = try test.run()
        #expect(trial.report.moved.map(\.itemID) == moved, sourceLocation: sourceLocation)
        #expect(trial.report[.moved].all == moved.count, sourceLocation: sourceLocation)
        #expect(!trial.report.movedWereTaken)
        #expect(try trial.annotations() == before, sourceLocation: sourceLocation)
        test.includesMoved = true
        let run = try test.run()
        #expect(run.report.moved == trial.report.moved && run.report.movedWereTaken, sourceLocation: sourceLocation)
        var expected = before
        for id in moved { expected[id] = everything }
        #expect(try run.annotations() == expected, sourceLocation: sourceLocation)
    }

    @Test func aMovedPhotoIsListedApartAndTakenOnlyIfTheRunIsToldSo() throws {
        let test = try TestTakeover()
        try test.addFolder("library/new")
        let item = try test.addItem("library/new/A.jpg", captured: noon)
        addRejected(test, "library/a.jpg", captured: noon)
        try expectMoved(test, to: [item])
        let report = try test.run().report
        #expect(report.moved.map(\.from) == ["/Volumes/photos/library/a.jpg"] && report.moved.map(\.to) == ["library/new/A.jpg"])
        #expect(report.text.contains("/Volumes/photos/library/a.jpg → library/new/A.jpg"))
    }

    @Test func thePhotosOfAMovedFolderAreFound() throws {
        let test = try TestTakeover()
        // chidori still knows the first folder, and never knew the second one.
        try test.addFolder("library/2018", .stale, isMissing: true)
        try test.addFolder("library/trips")
        let items = try ["trips/a.jpg", "trips/b.jpg"].map { try test.addItem("library/" + $0) }
        addRejected(test, "library/2018/a.jpg")
        addRejected(test, "library/2019/rome/b.jpg")
        try expectMoved(test, to: items)
    }

    @Test func aRenamedFileIsSkipped() throws {
        let test = try TestTakeover()
        try test.addItem("library/b.jpg", captured: noon)
        addRejected(test, "library/a.jpg", captured: noon)
        try expectMoved(test, to: [])
        #expect(try test.run().report[.gone].all == 1)
    }

    @Test func twoCopiesOfWhichOneWasMovedAreSkipped() throws {
        let test = try TestTakeover()
        try test.addFolder("library/copies")
        try test.addFolder("library/new")
        let copy = try test.addItem("library/copies/a.jpg")
        let moved = try test.addItem("library/new/a.jpg")
        addRejected(test, "library/a.jpg")
        test.add("library/copies/a.jpg")
        try expectMoved(test, to: [])
        #expect(try test.run().report[.ambiguous].all == 1)
        #expect(try test.run().annotations() == [copy: nothing, moved: nothing])
    }

    @Test func aNewPhotoWithTheSameNameInTheOldPlaceGetsNothing() throws {
        let test = try TestTakeover()
        try test.addFolder("library/new")
        try test.addItem("library/a.jpg", size: 2_000)
        let moved = try test.addItem("library/new/a.jpg")
        addRejected(test, "library/a.jpg")
        try expectMoved(test, to: [moved])
    }

    @Test func aPhotoElsewhereWithItsOwnRecordIsNotTheMovedOne() throws {
        let test = try TestTakeover()
        try test.addFolder("library/new")
        try test.addItem("library/new/a.jpg")
        addRejected(test, "library/a.jpg")
        // LightCraft has another file size there, so this record doesn't fit the item.
        test.add("library/new/a.jpg", size: 5)
        try expectMoved(test, to: [])
        #expect(try test.run().report[.ambiguous].all == 1)
    }

    @Test(arguments: ["library/not indexed/a.jpg", "/Volumes/other/a.jpg", "library/gone/a.jpg"])
    func aSecondPhotoOfLightCraftThatFitsMakesItAmbiguous(_ other: String) throws {
        let test = try TestTakeover()
        try test.addFolder("library/not indexed", .notIndexed, knowsSubfolders: false)
        try test.addFolder("library/new")
        try test.addItem("library/new/a.jpg")
        addRejected(test, "library/a.jpg")
        test.add(other)
        try expectMoved(test, to: [])
        // It can also be this one if LightCraft doesn't know its size.
        test.photos[1].size = 0
        try expectMoved(test, to: [])
        test.photos[1].size = 1_001
        try expectMoved(test, to: [1])
    }

    @Test func sizePixelsAndDateHaveToFitAMovedPhoto() throws {
        let test = try TestTakeover()
        try test.addFolder("library/new")
        for name in ["size", "pixels", "date", "no date"] {
            addRejected(test, "library/\(name).jpg", captured: noon)
        }
        try test.addItem("library/new/size.jpg", size: 1_001, captured: noon)
        try test.addItem("library/new/pixels.jpg", 40, 31, captured: noon)
        try test.addItem("library/new/date.jpg", captured: "2019-07-14T12:00:01")
        let item = try test.addItem("library/new/no date.jpg")
        try expectMoved(test, to: [item])
    }

    /// Such a video only says when it was made in UTC. chidori has the time that a clock beside the camera showed.
    @Test(arguments: ["2019-07-14T10:00:00Z", "2019-07-14T10:00:00.250z"])
    func aDateInUTCCountsAsUnknown(_ captured: String) throws {
        let test = try TestTakeover()
        try test.addFolder("library/new")
        let item = try test.addItem("library/new/a.mov", captured: noon, kind: .video)
        addRejected(test, "library/a.mov", captured: captured)
        try expectMoved(test, to: [item])
        // A second one can then be the same video too.
        try test.addFolder("library/newer")
        try test.addItem("library/newer/a.mov", captured: "2020-01-01T00:00:00", kind: .video)
        try expectMoved(test, to: [])
    }

    /// It can still be there. If a copy elsewhere got its keywords, a later run would leave it out.
    @Test func aPhotoInAFolderThatIsNotIndexedIsNotLookedForElsewhere() throws {
        let test = try TestTakeover()
        try test.addFolder("library/later", .notIndexed, knowsSubfolders: false)
        try test.addFolder("library/new")
        try test.addItem("library/new/a.jpg")
        addRejected(test, "library/later/a.jpg")
        try expectMoved(test, to: [])
        #expect(try test.run().report[.notIndexed].all == 1)
    }

    /// chidori has read the folder above, but never what other folders are in it.
    @Test func aPhotoInASubfolderThatChidoriNeverListedIsNotLookedForElsewhere() throws {
        let test = try TestTakeover()
        try test.addFolder("library/2019", knowsSubfolders: false)
        try test.addFolder("library/new")
        let item = try test.addItem("library/new/a.jpg")
        addRejected(test, "library/2019/rome/a.jpg")
        try expectMoved(test, to: [])
        #expect(try test.run().report[.notIndexed].all == 1)
        // Now it knows them, and this one isn't there.
        try test.change { try $0.execute(sql: "UPDATE folders SET subfolders_known = 1") }
        try expectMoved(test, to: [item])
    }

    @Test func aVirtualCopyMovesAlong() throws {
        let test = try TestTakeover()
        try test.addFolder("library/new")
        let item = try test.addItem("library/new/a.jpg")
        let original = test.add("library/a.jpg", label: .red, flag: .reject)
        test.add("library/a.jpg", keywords: ["Rome"], label: .blue, copyOf: original)
        test.includesMoved = true
        #expect(try test.run().annotations() == [item: everything])
    }

    @Test func captureTimesAreReadAsIfTheyWereInUTC() throws {
        let times: [(String, Int64)] = [
            ("1970-01-01T00:00:00", 0), ("1969-12-31T23:59:59", -1), ("2000-02-29T12:30:15", 951_827_415),
            ("2100-03-01T00:00:00", 4_107_542_400), ("2019-07-14T15:21:07", 1_563_117_667),
        ]
        for (text, seconds) in times { #expect(secondsOfCapture(text) == seconds) }
        #expect(secondsOfCapture("2019-07-14T15:21:07.25+02:00") == secondsOfCapture("2019-07-14 15:21:07"))
        for text in ["", "2019-07-14", "2019-13-14T15:21:07", "2019-07-14T15:2x:07"] { #expect(secondsOfCapture(text) == nil) }
    }
}
