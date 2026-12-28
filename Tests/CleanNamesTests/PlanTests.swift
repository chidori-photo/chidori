// Covers no feature file: the clean names for files on the NAS aren't part of the app (#970).
import ChidoriDomain
import Foundation
import GRDB
import LightCraftTakeover
import Testing
@testable import CleanNames

/// What chidori calls a file, and whether it can have its new name. All of it is known before anything is renamed.
@Suite struct PlanTests {
    private let composed = "\u{304C}", decomposed = "\u{304B}\u{3099}"

    @Test func aMadeUpNameIsFoundBySizeAndTime() throws {
        let nas = try MadeUpNAS()
        try nas.file(RealName("12:30.jpg"), shown: "A1B2C~1.JPG")
        try nas.file(RealName("why?.jpg"), shown: "C3D4E~1.JPG")
        try nas.file("other.jpg")
        try nas.want("12:30.jpg", "12-30.jpg")
        try nas.want("why?.jpg", "why.jpg")
        let run = try nas.prepare()
        #expect(try run.names() == ["12:30.jpg → 12-30.jpg", "why?.jpg → why.jpg"])
        #expect(run.prepared.itemsWithNewPath == 2)
        // chidori's catalog isn't touched.
        #expect(try MadeUpNAS.rows(nas.catalog, "SELECT display_name FROM media_items ORDER BY id") == ["A1B2C~1.JPG", "C3D4E~1.JPG", "other.jpg"])
    }

    @Test func ofFilesWithTheSameSizeAndTimeTheContentsDecide() throws {
        let nas = try MadeUpNAS()
        let first = try nas.file(RealName("a:1.jpg"), shown: "Z~1.JPG", milliseconds: 5_000, hash: "a")
        let second = try nas.file(RealName("a:2.jpg"), shown: "A~1.JPG", milliseconds: 5_000, hash: "b")
        try nas.want("a:1.jpg", "a1.jpg")
        try nas.want("a:2.jpg", "a2.jpg")
        let run = try nas.prepare()
        try run.renameOnTheNAS()
        try run.apply()
        #expect(try run.check().passed)
        #expect(try MadeUpNAS.paths(run.file("after.sqlite")) == [first: "library/a1.jpg", second: "library/a2.jpg"])
    }

    /// One without a fingerprint can only be the last that is left. Of two, nobody knows.
    @Test(arguments: [(["a", nil], true), ([nil, nil], false), (["a", "a"], false), (["c", nil], false), (["a", "c"], false)] as [([String?], Bool)])
    func whatContentsCantTellApartKeepsItsName(known: [String?], isSure: Bool) throws {
        let nas = try MadeUpNAS()
        try nas.file(RealName("a:1.jpg"), shown: "Z~1.JPG", milliseconds: 5_000, hash: "a", known: .some(known[0]))
        try nas.file(RealName("a:2.jpg"), shown: "A~1.JPG", milliseconds: 5_000, hash: known == ["a", "a"] ? "a" : "b", known: .some(known[1]))
        try nas.file(RealName("b:3.jpg"), shown: "B~1.JPG")
        try nas.want("a:1.jpg", "a1.jpg")
        try nas.want("a:2.jpg", "a2.jpg")
        try nas.want("b:3.jpg", "b3.jpg")
        let run = try nas.prepare()
        let kept = known == ["a", "c"] ? ["a:2.jpg"] : isSure ? [] : ["a:1.jpg", "a:2.jpg"]
        #expect(try run.kept(.unsure) == kept)
        #expect(run.prepared.renames == 3 - kept.count)
    }

    @Test func timesToTheMillisecondCanTellThemApart() throws {
        let nas = try MadeUpNAS()
        let first = try nas.file(RealName("a:1.jpg"), shown: "Z~1.JPG", milliseconds: 5_100)
        let second = try nas.file(RealName("a:2.jpg"), shown: "A~1.JPG", milliseconds: 5_200)
        try nas.want("a:1.jpg", "a1.jpg")
        try nas.want("a:2.jpg", "a2.jpg")
        let run = try nas.prepare()
        try run.renameOnTheNAS()
        try run.apply()
        #expect(try run.check().passed)
        #expect(try MadeUpNAS.paths(run.file("after.sqlite")) == [first: "library/a1.jpg", second: "library/a2.jpg"])
    }

    /// Somebody has changed one of them since, and nobody knows which.
    @Test(arguments: [[5_100], [5_100, 5_300]]) func oneEqualTimeOfTwoIsNotEnough(onTheNAS: [Int64]) throws {
        let nas = try MadeUpNAS()
        for (number, time) in onTheNAS.enumerated() {
            try nas.file(RealName("a:\(number).jpg"), shown: nil, milliseconds: time)
            try nas.want("a:\(number).jpg", "a\(number).jpg")
        }
        for (name, time) in [("X~1.JPG", 5_100), ("Y~1.JPG", 5_200)] as [(String, Int64)] {
            _ = try nas.item(name, in: nas.folderID(""), milliseconds: time)
        }
        try nas.file("b .jpg")
        try nas.want("b .jpg", "b.jpg")
        #expect(try nas.prepare().kept(.unsure).count == onTheNAS.count)
    }

    /// Fingerprints that differ say more than an equal size and time.
    @Test func otherContentsAreAnotherFile() throws {
        let nas = try MadeUpNAS()
        try nas.file(RealName("a:1.jpg"), shown: "Z~1.JPG", hash: "a", known: "b")
        try nas.file(RealName("b:1.jpg"), shown: "Y~1.JPG")
        try nas.want("a:1.jpg", "a1.jpg")
        try nas.want("b:1.jpg", "b1.jpg")
        #expect(try nas.prepare().kept(.unsure) == ["a:1.jpg"])
    }

    /// chidori knows `plain.jpg` by its name. It has other contents by now, and a copy of the old ones has a name that the share can't show.
    @Test func aFileThatChidoriKnowsByNameIsNoOther() throws {
        let nas = try MadeUpNAS()
        try nas.file(RealName("plain.jpg"), shown: nil, size: 2)
        _ = try nas.item("plain.jpg", in: nas.folderID(""), size: 1, milliseconds: 9_000)
        try nas.file(RealName("copy: 1.jpg"), shown: nil, size: 1, milliseconds: 9_000)
        try nas.want("copy: 1.jpg", "copy 1.jpg")
        try nas.want("plain.jpg", "plainer.jpg")
        let run = try nas.prepare()
        #expect(try run.kept(.changed) == ["plain.jpg"])
        #expect(try run.names() == ["copy: 1.jpg → copy 1.jpg"])
        #expect(run.prepared.itemsWithNewPath == 0)
    }

    @Test func charactersThatTheShareReplacesAreTheSameName() throws {
        let nas = try MadeUpNAS()
        try nas.folder(RealName("Dogs | Cats  1"), shown: "Dogs \u{F027} Cats  1")
        try nas.folder(RealName("Birds  : 1"), shown: "Birds  \u{F022} 1")
        try nas.file(RealName("Dogs | Cats  1/a .jpg"), shown: "a .jpg")
        try nas.want("Dogs | Cats  1", "Dogs | Cats 1", isFolder: true)
        try nas.want("Birds  : 1", "Birds 1", isFolder: true)
        let run = try nas.prepare()
        try run.renameOnTheNAS()
        #expect(try run.apply().folders == 2)
        #expect(try run.check().passed)
        #expect(try MadeUpNAS.rows(run.file("after.sqlite"), "SELECT display_path FROM folders ORDER BY id")
            == ["library", "library/Dogs \u{F027} Cats 1", "library/Birds 1"])
    }

    @Test func aCharacterThatNobodyHasSeenIsRefused() throws {
        let nas = try MadeUpNAS()
        try nas.folder(RealName("Dogs | Cats  1"), shown: "DOGSC~1")
        try nas.file("Dogs | Cats  1/a.jpg")
        try nas.file("b .jpg")
        try nas.want("Dogs | Cats  1", "Dogs | Cats 1", isFolder: true)
        try nas.want("b .jpg", "b.jpg")
        let run = try nas.prepare()
        #expect(try run.kept(.unknownCharacter) == ["Dogs | Cats  1"])
        #expect(run.prepared.renames == 1)
    }

    // MARK: - Folders

    @Test func aFolderWithAMadeUpNameIsFoundByWhatIsInIt() throws {
        let nas = try MadeUpNAS()
        for (name, shown) in [("Day: 1", "DAY1~1"), ("Day: 2", "DAY2~1")] {
            try nas.folder(RealName(name), shown: shown)
            try nas.file("\(name)/1.jpg")
            try nas.folder(RealName("\(name)/in: it"), shown: "INIT~1")
            try nas.file(RealName("\(name)/in: it/x?.jpg"), shown: "X~1.JPG")
            try nas.want(name, name.replacing(":", with: ""), isFolder: true)
            try nas.want("\(name)/in: it", "in it", isFolder: true)
            try nas.want("\(name)/in: it/x?.jpg", "x.jpg")
        }
        let run = try nas.prepare()
        #expect(run.prepared.kept == 0)
        try run.renameOnTheNAS()
        try run.apply()
        let answer = try run.check()
        #expect(answer.passed, "\(answer.text)")
        #expect(try Set(MadeUpNAS.paths(run.file("after.sqlite")).values)
            == ["library/Day 1/1.jpg", "library/Day 1/in it/x.jpg", "library/Day 2/1.jpg", "library/Day 2/in it/x.jpg"])
    }

    @Test func foldersThatNobodyCanTellApartKeepEverythingInThem() throws {
        let nas = try MadeUpNAS()
        for (name, shown) in [("Day: 1", "DAY1~1"), ("Day: 2", "DAY2~1")] {
            try nas.folder(RealName(name), shown: shown)
            try nas.file(RealName("\(name)/1 .jpg"), shown: "1 .jpg", milliseconds: 5_000)
            try nas.want(name, name.replacing(":", with: ""), isFolder: true)
            try nas.want("\(name)/1 .jpg", "1.jpg")
        }
        try nas.file("b .jpg")
        try nas.want("b .jpg", "b.jpg")
        let run = try nas.prepare()
        #expect(try run.kept(.unsure) == ["Day: 1", "Day: 1/1 .jpg", "Day: 2", "Day: 2/1 .jpg"])
        #expect(run.prepared.renames == 1)
    }

    /// chidori knows a file in it that isn't there. So it may be another folder.
    @Test func aFolderThatLacksSomethingKeepsItsName() throws {
        let nas = try MadeUpNAS()
        let day = try #require(try nas.folder(RealName("Day: 1"), shown: "DAY1~1"))
        try nas.file("Day: 1/1.jpg")
        _ = try nas.item("2.jpg", in: day)
        try nas.file("b .jpg")
        try nas.want("Day: 1", "Day 1", isFolder: true)
        try nas.want("b .jpg", "b.jpg")
        #expect(try nas.prepare().kept(.unsure) == ["Day: 1"])
    }

    /// Of two folders with the same in them, one is only on the NAS, or only in the catalog.
    @Test(arguments: [("DAY1~1", nil), (nil, "DAY1~1")] as [(String?, String?)])
    func aFolderThatIsThereTwiceOnOneSideKeepsItsName(shown: String?, other: String?) throws {
        let nas = try MadeUpNAS()
        try nas.folder(RealName("Day: 1"), shown: shown ?? "DAY1~1")
        try nas.file(RealName("Day: 1/1.jpg"), shown: "1.jpg", milliseconds: 5_000)
        if other == nil {
            try nas.folder(RealName("Day: 2"), shown: nil)
            try nas.file(RealName("Day: 2/1.jpg"), shown: nil, milliseconds: 5_000)
        } else {
            let second = try nas.folder(RealName("Day 9"), shown: "DAY2~1")
            _ = try nas.item("1.jpg", in: #require(second), milliseconds: 5_000)
            nas.things.removeAll { $0.path == RealName("Day 9") }
        }
        try nas.file("b .jpg")
        try nas.want("Day: 1", "Day 1", isFolder: true)
        try nas.want("b .jpg", "b.jpg")
        #expect(try nas.prepare().kept(.unsure) == ["Day: 1"])
    }

    /// chidori knows nothing in the first, and another folder in the second.
    @Test func whatIsInAFolderHasToSayWhichOneItIs() throws {
        let nas = try MadeUpNAS()
        try nas.folder("a")
        try nas.folder(RealName("a/Day: 1"), shown: "DAY1~1")
        try nas.file(RealName("a/Day: 1/1.jpg"), shown: nil)
        try nas.folder("b")
        let second = try nas.folder(RealName("b/Day: 1"), shown: "DAY1~1")
        try nas.file("b/Day: 1/1.jpg")
        try nas.folder(RealName("b/Day: 1/Rome"), shown: "Paris")
        #expect(second != nil)
        try nas.file("b .jpg")
        for parent in ["a", "b"] { try nas.want("\(parent)/Day: 1", "Day 1", isFolder: true) }
        try nas.want("b .jpg", "b.jpg")
        #expect(try nas.prepare().kept(.unsure) == ["a/Day: 1", "b/Day: 1"])
    }

    @Test func whatChidoriDoesntKnowIsOnlyRenamedOnTheNAS() throws {
        let nas = try MadeUpNAS()
        try nas.folder(RealName("new "), shown: nil)
        try nas.file(RealName("new /1 .jpg"), shown: nil)
        try nas.file(RealName("notes .txt"), shown: nil)
        try nas.file("b.jpg")
        try nas.want("new ", "new", isFolder: true)
        try nas.want("new /1 .jpg", "1.jpg")
        try nas.want("notes .txt", "notes.txt")
        let run = try nas.prepare()
        #expect(run.prepared.renames == 3 && run.prepared.itemsWithNewPath == 0)
        try run.renameOnTheNAS()
        #expect(try run.apply() == (0, 0, 0))
        #expect(try run.check().passed)
    }

    /// chidori knows something here by a made-up name, so it may be this one too. The second check says so, and would
    /// refuse the whole run once everything is renamed.
    @Test func whatIsBesideAMadeUpNameIsntCalledUnknown() throws {
        let nas = try MadeUpNAS()
        try nas.file(RealName("12:30.jpg"), shown: "A1B2C~1.JPG")
        try nas.file(RealName("new:1.jpg"), shown: nil, size: 7)
        try nas.folder(RealName("Day: 1"), shown: "DAY1~1")
        try nas.file("Day: 1/1.jpg")
        try nas.folder(RealName("Day: 2"), shown: nil)
        try nas.file(RealName("Day: 2/2 .jpg"), shown: nil)
        try nas.want("12:30.jpg", "12-30.jpg")
        try nas.want("new:1.jpg", "new-1.jpg")
        try nas.want("Day: 1", "Day 1", isFolder: true)
        try nas.want("Day: 2", "Day 2", isFolder: true)
        try nas.want("Day: 2/2 .jpg", "2.jpg")
        let run = try nas.prepare()
        #expect(try run.names() == ["12:30.jpg → 12-30.jpg", "Day: 1 → Day 1"])
        #expect(try run.kept(.unsure) == ["new:1.jpg", "Day: 2", "Day: 2/2 .jpg"])
        try run.renameOnTheNAS()
        try run.apply()
        let answer = try run.check()
        #expect(answer.passed, "\(answer.text)")
    }

    /// Whatever the reason is, it stops everything while the NAS is as it was.
    @Test func aDisagreementOfTheCheckStopsEverythingBeforeTheNASIsTouched() throws {
        let nas = try MadeUpNAS()
        try nas.file(RealName("12:30.jpg"), shown: "A1B2C~1.JPG")
        try nas.file("b .jpg")
        try nas.want("12:30.jpg", "12-30.jpg")
        try nas.want("b .jpg", "b.jpg")
        let disagreement = nas.runs.appending(path: "disagreement.txt")
        _ = try nas.prepare()
        #expect(throws: NamesRefusal.checkDisagrees) {
            try NamesRun.prepare(catalog: nas.catalog, listing: nas.listing, folder: nas.runs, openPrograms: { [] }) { run in
                // As if the first program had missed that chidori knows two that fit.
                for name in ["before.sqlite", "after.sqlite"] {
                    let queue = try DatabaseQueue(path: run.appending(path: name).path)
                    try queue.write { try $0.execute(sql: """
                        INSERT INTO media_items (folder_id, kind, display_name, canonical_name, file_size, modified_at, date_added)
                        SELECT folder_id, kind, 'B~1.JPG', 'b~1.jpg', file_size, modified_at, 1 FROM media_items WHERE id = 1
                        """) }
                    try queue.close()
                }
            }
        }
        let text = try String(contentsOf: disagreement, encoding: .utf8)
        #expect(text.contains("\n12:30.jpg was renamed, but nobody can say for sure what chidori calls it\n") && !text.contains("b .jpg"), "\(text)")
        // There is no list that somebody could take to the NAS.
        func runs() throws -> [String] { try FileManager.default.contentsOfDirectory(atPath: nas.runs.path).filter { $0.hasPrefix("run") }.sorted() }
        #expect(try runs() == ["run-1"])
        let run = try nas.prepare()
        #expect(try runs() == ["run-1", "run-2"] && !FileManager.default.fileExists(atPath: disagreement.path))
        // What it was tried with isn't taken for the new catalog.
        #expect(!FileManager.default.fileExists(atPath: run.file("after.sqlite").path))
    }

    // MARK: - What is refused

    /// Such as once spaces at the start are gone. chidori would never show them again, with everything in the folder.
    @Test func aNameThatChidoriHidesIsRefused() throws {
        let nas = try MadeUpNAS()
        for name in [" .hidden.jpg", " Thumbs.db", "good .jpg"] { try nas.file(name) }
        try nas.folder(" @eaDir")
        // It was hidden before, so nothing changes.
        try nas.file(RealName("._good .jpg"), shown: nil)
        try nas.want(" .hidden.jpg", ".hidden.jpg")
        try nas.want(" Thumbs.db", "Thumbs.db")
        try nas.want(" @eaDir", "@eaDir", isFolder: true)
        try nas.want("good .jpg", "good.jpg")
        try nas.want("._good .jpg", "._good.jpg")
        let run = try nas.prepare()
        #expect(try run.kept(.hiddenName) == [" .hidden.jpg", " Thumbs.db", " @eaDir"])
        #expect(try run.names() == ["good .jpg → good.jpg", "._good .jpg → ._good.jpg"])
    }

    /// chidori would find a file by such a name, and take the renamed one for missing.
    @Test func aNameThatTheShareShowsByAMadeUpOneIsRefused() throws {
        let file = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../Tools/CleanNames/shown-names.json").standardizedFileURL
        let examples = try JSONDecoder().decode([String: [String]].self, from: Data(contentsOf: file))
        let nas = try MadeUpNAS()
        for (kind, names) in examples {
            for (number, name) in names.enumerated() {
                try nas.file("\(kind) \(number) .jpg")
                try nas.want("\(kind) \(number) .jpg", name)
            }
        }
        let run = try nas.prepare()
        let madeUp = try #require(examples["made up"]), plain = try #require(examples["as they are"])
        #expect(try Set(run.kept(.invalidName)) == Set(madeUp.indices.map { "made up \($0) .jpg" }))
        #expect(try Set(run.renames().map(\.new)) == Set(plain.map(RealName.init(_:))))
    }

    /// Somebody has put another file there, with the time of the first one.
    @Test func theSameNameWithOtherContentsIsRefused() throws {
        let nas = try MadeUpNAS()
        try nas.file(RealName("a .jpg"), shown: "a .jpg", hash: "a", known: "b")
        try nas.file(RealName("b .jpg"), shown: "b .jpg", hash: "b")
        try nas.want("a .jpg", "a.jpg")
        try nas.want("b .jpg", "b.jpg")
        let run = try nas.prepare()
        #expect(try run.kept(.changed) == ["a .jpg"])
        #expect(try run.names() == ["b .jpg → b.jpg"])
    }

    /// `just` starts the programs in the repository, where nobody wants these files.
    @Test(arguments: ["listing.jsonl", "./runs", "~/runs", ""]) func onlyWholePathsAreTaken(path: String) throws {
        #expect(throws: NamesRefusal.notAWholePath(path)) { try NamesRun.file(path) }
        #expect(try NamesRun.file("/x/listing.jsonl").path == "/x/listing.jsonl")
        let (status, text) = try runPython("check.py", "runs/run-1")
        #expect(status == 2 && text.contains("isn't a whole path"), "\(text)")
    }

    @Test func aNameThatIsTakenIsRefused() throws {
        for (new, there) in [("b.jpg", "b.jpg"), ("b.jpg", "B.JPG"), ("\(composed).jpg", "\(decomposed).jpg"), ("\(decomposed).jpg", "\(composed).jpg")] {
            let nas = try MadeUpNAS()
            try nas.file("b .jpg")
            try nas.file(RealName(there), shown: nil)
            try nas.file("c .jpg")
            try nas.want("b .jpg", new)
            try nas.want("c .jpg", "c.jpg")
            #expect(try nas.prepare().kept(.taken) == ["b .jpg"], "\(there)")
        }
    }

    /// Its own old name is no other one.
    @Test func aNameThatOnlyChangesItsCaseIsFree() throws {
        let nas = try MadeUpNAS()
        try nas.folder("ROME")
        let photo = try nas.file("ROME/1.JPG")
        try nas.want("ROME", "Rome", isFolder: true)
        try nas.want("ROME/1.JPG", "1.jpg")
        let run = try nas.prepare()
        #expect(run.prepared.kept == 0 && run.prepared.itemsWithNewPath == 0)
        try run.renameOnTheNAS()
        try run.apply()
        #expect(try run.check().passed)
        #expect(try MadeUpNAS.paths(run.file("after.sqlite")) == [photo: "library/Rome/1.jpg"])
    }

    /// A photo that chidori knows can have the name of a missing one. But one that it doesn't know would be taken for it.
    @Test func theNameOfAMissingPhotoIsOnlyFreeForOneThatChidoriKnows() throws {
        let nas = try MadeUpNAS()
        for name in ["a.jpg", "b.jpg"] { _ = try nas.item(name, in: nas.folderID(""), isMissing: true) }
        try nas.file("a .jpg")
        try nas.file(RealName("b .jpg"), shown: nil)
        try nas.want("a .jpg", "a.jpg")
        try nas.want("b .jpg", "b.jpg")
        let run = try nas.prepare()
        #expect(try run.names() == ["a .jpg → a.jpg"])
        #expect(try run.kept(.takenInCatalog) == ["b .jpg"])
    }

    @Test func eachReasonIsGiven() throws {
        let nas = try MadeUpNAS()
        for name in ["a .jpg", "a  .jpg", "c .jpg", "d .jpg", "e .jpg", "f .jpg", "good .jpg"] { try nas.file(name) }
        try nas.file(RealName(bytes: [0x66, 0xFF]), shown: nil)
        try nas.folder("f ")
        try nas.folder("g ")
        try nas.folder("h ")
        try nas.change { try $0.execute(sql: "UPDATE folders SET other_name = 'H ' WHERE display_name = 'h '") }
        try nas.want("h ", "h", isFolder: true)
        try nas.missingFolder("G", in: "")
        try nas.change { try $0.execute(sql: "UPDATE media_items SET other_name = 'E .jpg' WHERE display_name = 'e .jpg'") }
        // Without a file on the NAS, but chidori doesn't know that yet.
        _ = try nas.item("D.jpg", in: nas.folderID(""), size: 77)
        try nas.want("a .jpg", "a.jpg")
        try nas.want("a  .jpg", "A.jpg")
        for new in ["c.jpg", "cc.jpg"] { try nas.want("c .jpg", new) }
        try nas.want("d .jpg", "d.jpg")
        try nas.want("e .jpg", "e.jpg")
        for new in ["f .jpg", " f.jpg", "f.jpg ", "f.", "", "x/f.jpg"] { try nas.want("f .jpg", new) }
        try nas.want("f ", "f", isFolder: false)
        try nas.want("g ", "g", isFolder: true)
        try nas.want("gone .jpg", "gone.jpg")
        try nas.want("nowhere/1 .jpg", "1.jpg")
        try nas.want(RealName(bytes: [0x66, 0xFF]), "ff")
        try nas.want("good .jpg", "good.jpg")
        let run = try nas.prepare()
        #expect(try run.names() == ["good .jpg → good.jpg"])
        #expect(try run.kept(.sameNewName) == ["a .jpg", "a  .jpg"])
        #expect(try run.kept(.twice) == ["c .jpg", "c .jpg"])
        #expect(try run.kept(.takenInCatalog) == ["d .jpg", "g "])
        #expect(try run.kept(.twoSpellings) == ["h ", "e .jpg"])
        #expect(try run.kept(.invalidName).count == 6)
        #expect(try run.kept(.isAnotherKind) == ["f "])
        #expect(try run.kept(.isGone) == ["gone .jpg"])
        #expect(try run.kept(.folderIsGone) == ["nowhere/1 .jpg"])
        #expect(try run.kept(.unsure) == ["f\u{FFFD}"])
        #expect(run.prepared.kept == 18)
    }

    /// The photo may have come back, and chidori hasn't looked yet.
    @Test func whatChidoriKnowsAsMissingByThisNameIsUnsure() throws {
        let nas = try MadeUpNAS()
        _ = try nas.item("a .jpg", in: nas.folderID(""), isMissing: true)
        try nas.missingFolder("f ", in: "")
        try nas.file(RealName("a .jpg"), shown: nil)
        try nas.folder(RealName("f "), shown: nil)
        try nas.file("b .jpg")
        try nas.want("a .jpg", "a.jpg")
        try nas.want("f ", "f", isFolder: true)
        try nas.want("b .jpg", "b.jpg")
        #expect(try nas.prepare().kept(.unsure) == ["a .jpg", "f "])
    }

    @Test func aSmartCollectionThatWouldFindOtherPhotosIsReported() throws {
        let nas = try MadeUpNAS()
        try nas.folder("Rome  2019")
        for name in ["1.jpg", "2.jpg"] { try nas.file("Rome  2019/" + name) }
        try nas.file("sea  .jpg")
        try nas.change { db in
            for (name, rules) in [
                ("Lost", #"{"all":[{"pathContains":"rome  2019/"},{"not":{"label":"red"}}]}"#), ("Won", #"{"pathContains":"Rome 2019"}"#),
                ("Same", #"{"pathContains":"Rome"}"#), ("Root", #"{"pathContains":"library"}"#),
            ] {
                try db.execute(sql: "INSERT INTO smart_collections (name, canonical_name, rules) VALUES (?1, lower(?1), ?2)", arguments: [name, rules])
            }
        }
        try nas.want("Rome  2019", "Rome 2019", isFolder: true)
        try nas.want("sea  .jpg", "sea.jpg")
        let run = try nas.prepare()
        #expect(run.prepared.changedCollections == 2 && run.prepared.itemsWithNewPath == 3)
        let report = try run.text("report.txt")
        #expect(report.contains("Lost: “rome  2019/” is in 0 more paths, and not in 2 that had it"))
        #expect(report.contains("Won: “Rome 2019” is in 2 more paths, and not in 0 that had it"))
        #expect(!report.contains("Same:") && !report.contains("Root:"))
    }

    @Test func filesThatDontFitAreRefused() throws {
        let nas = try MadeUpNAS()
        try nas.file("b .jpg")
        #expect(throws: NamesRefusal.nothingToRename) { try nas.prepare() }
        try nas.want("b .jpg", "b.jpg")
        #expect(throws: NamesRefusal.programsOpen(["chidori"])) { try nas.prepare(openPrograms: ["chidori"]) }
        _ = try nas.prepare()
        let whole = try Data(contentsOf: nas.listing), lines = whole.split(separator: UInt8(ascii: "\n"))
        func prepare(_ data: Data) throws {
            try data.write(to: nas.listing)
            _ = try NamesRun.prepare(catalog: nas.catalog, listing: nas.listing, folder: nas.runs, openPrograms: { [] })
        }
        #expect(throws: NamesRefusal.incompleteFile("listing.jsonl")) { try prepare(whole.dropLast()) }
        #expect(throws: NamesRefusal.incompleteFile("listing.jsonl")) { try prepare(Data((lines.dropLast(2) + lines.suffix(1)).joined(separator: Data("\n".utf8)) + Data("\n".utf8))) }
        #expect(throws: NamesRefusal.wrongFile("listing.jsonl")) { try prepare(Data("{}\n".utf8)) }
        #expect(throws: TakeoverRefusal.runsBesideTheCatalog) {
            try NamesRun.prepare(
                catalog: nas.catalog, listing: nas.listing, folder: nas.base.appending(path: "chidori/runs"), openPrograms: { [] })
        }
        // No half run stays.
        #expect(try FileManager.default.contentsOfDirectory(atPath: nas.runs.path).filter { $0.hasPrefix("run") } == ["run-1"])
        try Data().write(to: nas.runs.appending(path: "leave-out.txt"))
        #expect(throws: NamesRefusal.folderOfTheTakeover) { try prepare(whole) }
    }
}
