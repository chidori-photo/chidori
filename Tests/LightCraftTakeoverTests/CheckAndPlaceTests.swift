// Covers no feature file: the takeover from LightCraft isn't part of the app (#470).
import ChidoriDomain
import ChidoriPersistence
import Foundation
import GRDB
import Testing
@testable import LightCraftTakeover

@Suite struct CheckAndPlaceTests {
    /// Something of everything that a run can take, and of what it leaves alone.
    private func makeTest() throws -> (TestTakeover, items: [Int64]) {
        let test = try TestTakeover()
        for folder in ["Rome", "new"] { try test.addFolder("library/" + folder) }
        let items = try [
            test.addItem("library/1.jpg"), test.addItem("library/Rome/2.jpg", label: .green, rating: 4, keywords: [["Mine"]]),
            test.addItem("library/only here.jpg", label: .purple), test.addItem("library/new/moved.jpg"), test.addItem("library/raw.cr2", kind: .unsupported),
        ]
        test.add("library/1.jpg", keywords: ["Places|Rome", "Family"], label: .red, flag: .reject)
        test.add("library/ROME/2.jpg", keywords: ["Family"], label: .red, flag: .reject)
        test.add("library/moved.jpg", keywords: ["Family"], label: .blue)
        test.add("library/raw.cr2", keywords: ["Places"], label: .blue, flag: .reject)
        test.add("library/later/3.jpg", keywords: ["Places|Paris"], label: .blue)
        test.listed = ["Archive|2019"]
        test.labelNames = [.red: "To print"]
        test.folderLabels = ["/Volumes/photos/library/Rome": .yellow, "/Volumes/photos/library/later": .red]
        test.addSmartAlbum("Red", in: test.addAlbumFolder("Colors"), [rule("label", "is", "red")])
        return (test, items)
    }

    private func expectPassed(_ answer: TestTakeover.CheckAnswer, sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(answer.passed, "\(answer.text)", sourceLocation: sourceLocation)
        #expect(answer.checks.count > 10, sourceLocation: sourceLocation)
    }

    private func swap(_ test: TestTakeover, _ run: TestTakeover.Run, openPrograms: @escaping () -> [String] = { [] }) -> CatalogSwap {
        CatalogSwap(catalog: test.catalog, run: run.folder, openPrograms: openPrograms)
    }

    private func refusal(_ body: () throws -> Any) -> SwapRefusal? {
        do {
            _ = try body()
            return nil
        } catch {
            return error as? SwapRefusal
        }
    }

    /// Everything in the folders of the catalog and of the runs, by name, but for the files that only SQLite uses.
    private func files(_ test: TestTakeover) throws -> [String: Data?] {
        let files = FileManager.default
        return try Dictionary(uniqueKeysWithValues: files.subpathsOfDirectory(atPath: test.base.path)
            .filter { !$0.hasSuffix("-shm") && !$0.hasSuffix("-wal") }.map { ($0, files.contents(atPath: test.base.appending(path: $0).path)) })
    }

    // MARK: - The whole way

    @Test func aRunIsCheckedPutInPlaceAndTakenBack() throws {
        let (test, items) = try makeTest()
        test.includesMoved = true
        let original = try files(test)["chidori/catalog.sqlite"]
        let run = try test.run()
        try expectPassed(test.check(run))
        let aside = try swap(test, run).putInPlace()

        // chidori opens the new catalog, which has what LightCraft had.
        #expect(try TestTakeover.annotations(test.catalog) == [
            items[0]: .init(label: .red, rating: -1, keywords: ["Places|Rome", "Family"]),
            items[1]: .init(label: .green, rating: 4, keywords: ["Mine", "Family"]), items[2]: .init(label: .purple),
            items[3]: .init(label: .blue, keywords: ["Family"]), items[4]: .init(label: .blue),
        ])
        #expect(try TestTakeover.folderLabels(test.catalog) == ["library/Rome": .yellow])
        #expect(try TestTakeover.datesAdded(test.catalog).values.count { $0 == 1 } == 1)
        #expect(try test.open().collectionTree().collections.map { $0.name?.text } == ["Red"])
        // The old one is beside it, as it was.
        #expect(aside == test.base.appending(path: "chidori before LightCraft run-1", directoryHint: .isDirectory))
        #expect(try files(test)["chidori before LightCraft run-1/catalog.sqlite"] == original)

        // Now `taken.sqlite` beside the runs is this run's own. The check has the one from before.
        try expectPassed(test.check(run))

        // The maintainer goes on, and a later run takes the folder that is indexed now.
        try test.change { try $0.execute(sql: """
            UPDATE media_items SET color_label = NULL WHERE id = \(items[0]);
            UPDATE folders SET color_label = NULL
            """) }
        try test.addFolder("library/later")
        let later = try test.addItem("library/later/3.jpg")
        let second = try test.run()
        try expectPassed(test.check(second))
        #expect(refusal { try swap(test, run).putInPlace() } == .alreadyInPlace)
        _ = try swap(test, second).putInPlace()
        #expect(try TestTakeover.annotations(test.catalog)[items[0]]?.label == nil)
        #expect(try TestTakeover.annotations(test.catalog)[later] == .init(label: .blue, keywords: ["Places|Paris"]))
        #expect(try TestTakeover.folderLabels(test.catalog) == ["library/later": .red])
        let before = try files(test)

        // And back, one after the other.
        #expect(refusal { try swap(test, run).goBack() } == .anotherRunInPlace)
        let after = try swap(test, second).goBack()
        #expect(after.lastPathComponent == "chidori with LightCraft run-2")
        // What was noted went along with it, and what belongs to the other one is beside the runs again.
        let moved = try files(test)
        #expect(moved["chidori with LightCraft run-2/taken.sqlite"] == before["takeover/run-2/taken.sqlite"] && moved["chidori/taken.sqlite"] == nil)
        #expect(moved["takeover/taken.sqlite"] == before["takeover/run-1/taken.sqlite"])
        #expect(try test.run().report[.takenBefore].all == 3)
        _ = try swap(test, run).goBack()
        #expect(try files(test)["chidori/catalog.sqlite"] == original)
        #expect(refusal { try swap(test, run).goBack() } == .notInPlace)
        // Without what the runs have noted, so that the next one takes everything again.
        #expect(try files(test)["takeover/taken.sqlite"] == nil)
        #expect(try test.run().report[.takenBefore].all == 0)
        // Nothing was deleted: each catalog and what belongs to it is somewhere.
        let now = try Set(files(test).values.compactMap(\.self))
        for (name, data) in before where name.hasSuffix(".sqlite") { #expect(now.contains(try #require(data)), "\(name)") }

        // The same run can be put in place once more.
        _ = try swap(test, run).putInPlace()
        #expect(try TestTakeover.annotations(test.catalog)[items[0]]?.label == .red)
        #expect(try swap(test, run).goBack().lastPathComponent == "chidori with LightCraft run-1 2")
    }

    /// As the maintainer's Mac has them since the takeover. The names of these folders must not change.
    @Test func whatWasPutInPlaceBeforeCanStillBeTakenBack() throws {
        let (test, _) = try makeTest()
        let original = try files(test)["chidori/catalog.sqlite"]
        let run = try test.run()
        let files = FileManager.default, folder = test.catalog.deletingLastPathComponent()
        // By hand, so that this doesn't follow the program if that changes.
        let before = test.base.appending(path: "chidori before LightCraft run-1")
        try files.moveItem(at: folder, to: before)
        try files.createDirectory(at: folder, withIntermediateDirectories: false)
        try files.copyItem(at: run.folder.appending(path: "after.sqlite"), to: test.catalog)
        try files.copyItem(at: run.folder.appending(path: "taken.sqlite"), to: test.folder.appending(path: "taken.sqlite"))
        #expect(refusal { try swap(test, run).putInPlace() } == .alreadyInPlace)
        #expect(try swap(test, run).goBack().lastPathComponent == "chidori with LightCraft run-1")
        #expect(try self.files(test)["chidori/catalog.sqlite"] == original && !files.fileExists(atPath: before.path))
    }

    /// The folder of the catalog is moved aside, and the runs would go along, with the note of how to finish.
    @Test func theFolderForTheRunsCannotBeBesideTheCatalog() throws {
        let (test, _) = try makeTest()
        let run = try test.run()
        try expectPassed(test.check(run))
        let beside = test.catalog.deletingLastPathComponent().appending(path: "deeper/runs")
        try test.writeLibrary()
        let takeover = Takeover(library: test.library, catalog: test.catalog, folder: beside, mountPoints: test.mountPoints)
        #expect(throws: TakeoverRefusal.runsBesideTheCatalog) { try takeover.run(openPrograms: { [] }) }
        #expect(!FileManager.default.fileExists(atPath: beside.path), "nothing is made there")

        // Or it was moved there after the run.
        try FileManager.default.createDirectory(at: beside.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: test.folder, to: beside)
        let before = try files(test)
        let swap = CatalogSwap(catalog: test.catalog, run: beside.appending(path: run.folder.lastPathComponent), openPrograms: { [] })
        #expect(throws: TakeoverRefusal.runsBesideTheCatalog) { try swap.putInPlace() }
        #expect(throws: TakeoverRefusal.runsBesideTheCatalog) { try swap.goBack() }
        #expect(try files(test) == before)
    }

    @Test func aRunThatStartsCleanIsCheckedAndPutInPlace() throws {
        let (test, items) = try makeTest()
        let used = try test.open().createSmartCollection(named: CollectionName("Trial"), rules: RuleTree(.rejected), inFolder: nil)
        test.startsClean = true
        let first = try test.run()
        try expectPassed(test.check(first))
        _ = try swap(test, first).putInPlace()
        #expect(try TestTakeover.annotations(test.catalog)[items[1]] == .init(label: .red, rating: -1, keywords: ["Family"]))
        #expect(try TestTakeover.annotations(test.catalog)[items[2]] == .init())

        // Again, after a run that is in place. What that one has noted doesn't count.
        let second = try test.run()
        #expect(!FileManager.default.fileExists(atPath: second.folder.path + "/taken-before.sqlite"))
        try expectPassed(test.check(second))
        #expect(try second.annotations() == first.annotations())
        // What should be gone, but isn't.
        try change(second, "INSERT INTO smart_collections (id, name, canonical_name, rules) VALUES (\(used.id), 'x', 'x', '{\"rejected\":true}')")
        #expect(try !test.check(second).passed)
    }

    /// Written by LightCraft itself, with changes in the log.
    @Test func aLibraryThatLightCraftHasWrittenIsChecked() throws {
        let test = try TestTakeover(), library = try TestLibrary(.log)
        for folder in ["2001", "2002", "2004", "2010"] { try test.addFolder("library/" + folder) }
        // Found, removed, with keywords and a label from the log, and with another size since.
        try test.addItem("library/2001/IMG_0001.jpg", size: 1_000_001, 4_032, 3_024)
        try test.addItem("library/2002/IMG_0002.jpg", size: 1_000_002, 4_032, 3_024)
        try test.addItem("library/2004/IMG_0004.jpg", size: 1_000_004, 4_032, 3_024)
        try test.addItem("library/2010/IMG_0010.jpg", size: 78, 20, 10)
        let (folder, report) = try Takeover(
            library: library.library, catalog: test.catalog, folder: test.folder, mountPoints: ["/Volumes/photos"]).run(openPrograms: { [] })
        #expect(report[.found].all == 4 && report.folderLabels.map(\.result) == [.given])
        try expectPassed(test.check(.init(folder: folder, report: report)))
    }

    // MARK: - What the check finds

    private func change(_ run: TestTakeover.Run, in file: String = "after.sqlite", _ sql: String) throws {
        let queue = try DatabaseQueue(path: run.folder.appending(path: file).path)
        // The mistake can be one that the catalog itself refuses.
        try queue.writeWithoutTransaction { try $0.execute(sql: "PRAGMA foreign_keys = OFF; " + sql) }
        try queue.close()
    }

    @Test(arguments: [
        // Lost
        ("UPDATE media_items SET color_label = NULL WHERE display_name = '2.jpg'", "Everything that was added"),
        ("UPDATE media_items SET rating = -1 WHERE display_name = '2.jpg'", "Everything that was added"),
        ("DELETE FROM media_item_keywords WHERE keyword_id = (SELECT id FROM keywords WHERE name = 'Mine')", "Everything that was added"),
        ("UPDATE keywords SET name = 'mine' WHERE name = 'Mine'", "Everything that was added"),
        // Changed, or not in LightCraft
        ("UPDATE media_items SET modified_at = modified_at + 1 WHERE display_name = 'only here.jpg'", "Nothing else"),
        ("DELETE FROM media_items WHERE display_name = 'only here.jpg'", "Nothing else"),
        ("UPDATE folders SET index_state = 'stale' WHERE display_name = 'new'", "Nothing else"),
        ("DROP INDEX idx_media_items_file_size", "Nothing else"),
        ("""
        INSERT INTO media_items (folder_id, kind, display_name, canonical_name, file_size, modified_at, date_added)
        VALUES (1, 'photo', 'x.jpg', 'x.jpg', 1, 1, 1)
        """, "Nothing else"),
        ("UPDATE media_items SET folder_id = 99 WHERE display_name = 'only here.jpg'", "isn't damaged"),
        ("UPDATE media_items SET date_added = 2 WHERE display_name = 'only here.jpg'", "Date Added"),
        ("UPDATE media_items SET date_added = 1 WHERE display_name = '1.jpg'", "Date Added"),
        // Wrong or forgotten
        ("UPDATE media_items SET color_label = 'blue' WHERE display_name = '1.jpg'", "No photo got a label"),
        ("UPDATE media_items SET color_label = 'blue' WHERE display_name = 'moved.jpg'", "No photo got a label"),
        ("UPDATE media_items SET color_label = NULL WHERE display_name = '1.jpg'", "No label or rejection was forgotten"),
        ("UPDATE media_items SET rating = -1 WHERE display_name = 'only here.jpg'", "No photo was rejected"),
        ("UPDATE media_items SET rating = -1 WHERE display_name = 'raw.cr2'", "No photo was rejected"),
        ("UPDATE media_items SET rating = 0 WHERE display_name = '1.jpg'", "No label or rejection was forgotten"),
        ("DELETE FROM media_item_keywords WHERE item_id = 1 AND keyword_id = (SELECT id FROM keywords WHERE name = 'Rome')", "No keyword was forgotten"),
        ("INSERT INTO media_item_keywords SELECT 1, id FROM keywords WHERE name = 'Paris'", "No keyword was given"),
        // The tree
        ("DELETE FROM keywords WHERE name = '2019'", "The keywords are the same"),
        ("INSERT INTO keywords (name, canonical_name) VALUES ('More', 'more')", "The keywords are the same"),
        ("UPDATE keywords SET parent_id = NULL WHERE name = 'Paris'", "The keywords are the same"),
        ("UPDATE keywords SET name = 'PARIS' WHERE name = 'Paris'", "The keywords are the same"),
        // Folders, names and collections
        ("UPDATE folders SET color_label = NULL WHERE display_name = 'Rome'", "Folders have the labels"),
        ("UPDATE folders SET color_label = 'red' WHERE display_name = 'new'", "Folders have the labels"),
        ("UPDATE label_names SET name = 'Other', canonical_name = 'other'", "The names of the labels"),
        ("DELETE FROM smart_collections", "The rules of the smart collections"),
        (#"UPDATE smart_collections SET rules = '{"label":"yellow"}'"#, "The rules of the smart collections"),
        (#"UPDATE smart_collections SET rules = '{"kind":"video"}'"#, "The rules of the smart collections"),
        ("UPDATE smart_collections SET name = 'Trips', canonical_name = 'trips', folder_id = NULL", "Smart collections and their folders"),
        ("UPDATE smart_collections SET folder_id = NULL", "Smart collections and their folders"),
        ("UPDATE smart_collections SET name = 'Red 2', canonical_name = 'red 2'", "Smart collections and their folders"),
        ("UPDATE collection_folders SET name = 'Trips', canonical_name = 'trips'", "Smart collections and their folders"),
        ("INSERT INTO collection_folders (name, canonical_name) VALUES ('More', 'more')", "Smart collections and their folders"),
    ])
    func theCheckFindsAMistake(_ sql: String, _ title: String) throws {
        let (test, _) = try makeTest()
        let run = try test.run()
        try expectPassed(test.check(run))
        try change(run, sql)
        let answer = try test.check(run)
        #expect(!answer.passed)
        #expect(answer.checks.contains { !$0.problems.isEmpty && $0.title.contains(title) }, "\(answer.text)")
        #expect(refusal { try swap(test, run).putInPlace() } == .checkFailed)
    }

    /// Later runs believe it, and later checks do too. So a mistake in it would show nowhere else.
    @Test(arguments: [
        "DELETE FROM photos WHERE photo_id = 1",
        "INSERT INTO photos VALUES (99, 3, 1000, 1, 7)",
        "UPDATE photos SET item_id = 3 WHERE photo_id = 1",
        // One of the three things that it has was forgotten, or one that chidori can't have is noted.
        "UPDATE photos SET aspects = 3 WHERE photo_id = 1",
        "UPDATE photos SET aspects = 7 WHERE photo_id = 4",
        "UPDATE photos SET path_check = path_check + 1 WHERE photo_id = 1",
        "UPDATE photos SET file_size = 1 WHERE photo_id = 1",
        // The ID of another keyword.
        "UPDATE keywords SET keyword_id = (SELECT keyword_id FROM keywords WHERE path = CAST('places' AS BLOB)) WHERE path = CAST('family' AS BLOB)",
        "DELETE FROM keywords WHERE path = CAST('places|paris' AS BLOB)",
        "INSERT INTO keywords VALUES (CAST('more' AS BLOB), 1)",
        "DELETE FROM labeled_folders", "INSERT INTO labeled_folders VALUES (1)",
        "DELETE FROM label_names", "INSERT INTO label_names VALUES ('blue')",
        "DELETE FROM collections", "UPDATE collections SET rules = CAST('{}' AS BLOB)", #"UPDATE collections SET path = CAST('["Red"]' AS BLOB)"#,
        "UPDATE collections SET collection_id = 99", "UPDATE collection_folders SET folder_id = 99", "PRAGMA user_version = 5",
        // A folder and a photo of LightCraft instead of a smart collection.
        "UPDATE collections SET album_id = 1", "UPDATE collections SET album_id = 9",
    ])
    func theCheckFindsAMistakeInWhatLaterRunsBelieve(_ sql: String) throws {
        let (test, _) = try makeTest()
        let run = try test.run()
        try expectPassed(test.check(run))
        try change(run, in: "taken.sqlite", sql)
        let answer = try test.check(run)
        #expect(!answer.passed && answer.checks.contains { !$0.problems.isEmpty && ($0.title.contains("later runs") || $0.title.contains("Smart collections")) }, "\(answer.text)")
    }

    @Test func aSecondRunIsComparedWithWhatTheFirstHasDecided() throws {
        let (test, items) = try makeTest()
        let first = try test.run()
        try test.putInPlace(first)
        // The maintainer removes, renames and changes things in chidori. In LightCraft, a number belongs to another file by now.
        try test.change { try $0.execute(sql: """
            UPDATE media_items SET color_label = NULL, rating = 0 WHERE id = \(items[0]);
            UPDATE folders SET color_label = NULL;
            UPDATE keywords SET name = 'Travel', canonical_name = 'travel' WHERE name = 'Places';
            DELETE FROM media_item_keywords WHERE keyword_id = (SELECT id FROM keywords WHERE name = 'Rome');
            DELETE FROM keywords WHERE name = 'Rome';
            UPDATE smart_collections SET rules = '{"kind":"photo"}'
            """) }
        let other = try test.addItem("library/other.jpg")
        test.photos[1].path = "/Volumes/photos/library/other.jpg"
        test.add("library/Rome/2.jpg", keywords: ["Family", "Places|Rome|Forum"], label: .red)
        let run = try test.run()
        #expect(run.report[.otherFileBefore].all == 1)
        #expect(try run.annotations()[items[0]] == .init(keywords: ["Family"]) && run.annotations()[other] == .init())
        let answer = try test.check(run)
        expectPassed(answer)
        #expect(answer.checks.flatMap(\.notChecked).contains("places|paris, which chidori calls Travel|Paris since an earlier run"))
        #expect(answer.checks.flatMap(\.notChecked).contains { $0.hasPrefix("Colors > Red (number ") && $0.contains("One of the two was changed since") })

        // Everything that a later run could bring back.
        for sql in [
            "UPDATE media_items SET color_label = 'red' WHERE id = \(items[0])", "UPDATE media_items SET rating = -1 WHERE id = \(items[0])",
            "UPDATE folders SET color_label = 'yellow' WHERE display_name = 'Rome'",
            "INSERT INTO media_item_keywords SELECT \(items[0]), id FROM keywords WHERE name = 'Travel'",
            "UPDATE media_items SET color_label = 'red' WHERE id = \(other)",
        ] {
            let after = try Data(contentsOf: run.after)
            try change(run, sql)
            #expect(try !test.check(run).passed, "\(sql)")
            try after.write(to: run.after)
        }
        // What the first has noted has to stay.
        let taken = run.folder.appending(path: "taken.sqlite")
        for sql in ["DELETE FROM collection_folders", "UPDATE collection_folders SET folder_id = 99"] {
            let whole = try Data(contentsOf: taken)
            try change(run, in: "taken.sqlite", sql)
            #expect(try !test.check(run).passed, "\(sql)")
            try whole.write(to: taken)
        }
        // The number of the first, or none: the two still have the same.
        let number = try DatabaseQueue(path: run.folder.appending(path: "before.sqlite").path).read { try Int.fetchOne($0, sql: "PRAGMA user_version") }
        for number in try [#require(number), 0] {
            let whole = try (Data(contentsOf: run.after), Data(contentsOf: taken))
            for file in ["after.sqlite", "taken.sqlite"] { try change(run, in: file, "PRAGMA user_version = \(number)") }
            #expect(try test.check(run).text.contains("don't have the same new number"))
            try whole.0.write(to: run.after)
            try whole.1.write(to: taken)
        }
        // It has to come from the same run as the catalog.
        try expectPassed(test.check(run))
        try change(run, in: "taken-before.sqlite", "PRAGMA user_version = 5")
        #expect(refusal { try swap(test, run).putInPlace() } == .changedSinceTheCheck("taken-before.sqlite"))
        let changed = try test.check(run)
        #expect(changed.checks.filter { !$0.problems.isEmpty }.map(\.title) == ["The new catalog and what is noted for later runs belong together"])
    }

    /// A file that was gone and came back is another item in chidori. What was decided about its photo stays decided.
    @Test func aPhotoWhoseItemIsNewBringsNothingAgain() throws {
        let (test, items) = try makeTest()
        try test.putInPlace(test.run())
        try test.change { try $0.execute(sql: """
            DELETE FROM media_item_keywords WHERE item_id = \(items[0]);
            DELETE FROM media_items WHERE id = \(items[0])
            """) }
        let new = try test.addItem("library/1.jpg")
        let run = try test.run()
        #expect(try new != items[0] && run.annotations()[new] == .init())
        try expectPassed(test.check(run))
    }

    @Test(arguments: ["after.sqlite", "taken.sqlite"])
    func aDamagedFileIsFound(_ name: String) throws {
        let (test, _) = try makeTest()
        let run = try test.run(), file = run.folder.appending(path: name)
        // The number of its unused pages, in the header.
        var data = try Data(contentsOf: file)
        data[39] += 1
        try data.write(to: file)
        #expect(try test.check(run).checks.filter { !$0.problems.isEmpty }.map(\.title) == ["The new catalog isn't damaged"])
    }

    // MARK: - What was left out

    @Test func whatWasLeftOutIsTheListThatTheRunHasCopied() throws {
        let test = try TestTakeover()
        for number in 1...3 { try test.addItem("library/\(number).jpg") }
        // To chidori, the first two are one keyword. He keeps the first.
        test.add("library/1.jpg", keywords: ["Caf\u{E9}", "Places|Rome"])
        test.add("library/2.jpg", keywords: ["Cafe\u{301}", "Private|Rome"])
        test.add("library/3.jpg", keywords: ["PRIVATE|Rome|Forum", "Zero\u{200B}width"])
        try test.leaveOut("Cafe\u{301}\nprivate\r\n\nZero\\u{200B}width\n")
        let run = try test.run()
        #expect(try run.annotations() == [1: .init(keywords: ["Caf\u{E9}", "Places|Rome"]), 2: .init(), 3: .init()])
        // He goes on with the list for another run.
        try test.leaveOut("Family")
        try expectPassed(test.check(run))
        try Data("Family".utf8).write(to: run.folder.appending(path: "leave-out.txt"))
        let answer = try test.check(run)
        #expect(!answer.passed && answer.text.contains("Family is in leave-out.txt, but isn't in LightCraft"))
    }

    /// The program would have forgotten one, and says that he left it out.
    @Test func aKeywordThatOnlyTheReportCallsLeftOutIsMissing() throws {
        let (test, _) = try makeTest()
        let run = try test.run()
        try change(run, """
            DELETE FROM media_item_keywords WHERE keyword_id = (SELECT id FROM keywords WHERE name = 'Family');
            DELETE FROM keywords WHERE name = 'Family'
            """)
        try change(run, in: "taken.sqlite", "DELETE FROM keywords WHERE path = CAST('family' AS BLOB)")
        try changeReport(run) { report in
            let keyword = try #require((report["keywords"] as? [NSMutableDictionary])?.first { $0["path"] as? [String] == ["Family"] })
            keyword["state"] = "leftOut"
            for name in ["id", "chidoriPath"] { keyword.removeObject(forKey: name) }
        }
        let answer = try test.check(run)
        #expect(!answer.passed && answer.text.contains("family is missing"))
    }

    /// Such as LightCraft's own pictures, which have no path. Their keywords come along all the same.
    @Test func keywordsOfAPictureWithoutAPathAreNoMistake() throws {
        let (test, _) = try makeTest()
        test.add("", keywords: ["Drawn"])
        test.photos[test.photos.count - 1].isDrawn = true
        let run = try test.run()
        #expect(try run.keywords().contains("Drawn"))
        try expectPassed(test.check(run))
    }

    /// chidori doesn't compare what only changes how a character looks, and removes what nobody can see.
    @Test func namesThatChidoriChangesAreNoMistake() throws {
        let (test, items) = try makeTest()
        try test.give(items[0], [["\u{2764}"], ["Work", "\u{1F469}\u{1F4BB}"]])
        test.add("library/1.jpg", keywords: ["\u{2764}\u{FE0F}", "Work|\u{1F469}\u{200D}\u{1F4BB}"], label: .red, flag: .reject)
        test.labelNames[.blue] = "  Not\u{200B}  yet "
        let folder = test.addAlbumFolder(" My\u{200B}  trips")
        for name in ["Rom\u{E9}", "Rome\u{301}  ", "\u{2764}\u{FE0F}"] { test.addSmartAlbum(name, in: folder, [rule("label", "is", "red")]) }
        let run = try test.run()
        #expect(try run.collectionFolders().contains("My trips"))
        #expect(try Set(run.collections().keys).isSuperset(of: ["My trips/Rom\u{E9}", "My trips/Rom\u{E9} 2", "My trips/\u{2764}\u{FE0F}"]))
        try expectPassed(test.check(run))
    }

    /// He reads the report to decide, so it has to be about what was really done.
    @Test func aReportThatLeavesSomethingOutIsAMistake() throws {
        let (test, _) = try makeTest()
        test.addSmartAlbum("Stars", [rule("rating", "is", 5)])
        let run = try test.run(), file = run.folder.appending(path: "report.json"), whole = try Data(contentsOf: file)
        try expectPassed(test.check(run))
        func check(_ expected: String, _ change: (NSMutableDictionary) throws -> Void) throws {
            try changeReport(run, change)
            let answer = try test.check(run)
            #expect(!answer.passed && answer.text.contains(expected), "\(answer.text)")
            try whole.write(to: file)
        }
        try check("Stars is neither in chidori nor refused with a reason") { ($0["collections"] as? NSMutableArray)?.removeLastObject() }
        try check("Stars is neither in chidori nor refused with a reason") {
            (($0["collections"] as? NSMutableArray)?.lastObject as? NSMutableDictionary)?["reasons"] = [] as [Any]
        }
        try check("Colors > Red (number 1): the report says something else about it than the catalog") {
            (($0["collections"] as? NSMutableArray)?.firstObject as? NSMutableDictionary)?["state"] = "takenBefore"
        }
        try check("isn't in the report") { ($0["keywords"] as? NSMutableArray)?.removeLastObject() }
        try check("the report says something else about it than leave-out.txt and the catalog") {
            (($0["keywords"] as? NSMutableArray)?.firstObject as? NSMutableDictionary)?["state"] = "existing"
        }
    }

    // MARK: - Smart collections

    /// chidori finds it by its new path, LightCraft by the old one.
    @Test func aRuleAboutThePathOfAMovedPhotoIsWorkedOut() throws {
        let (test, _) = try makeTest()
        test.includesMoved = true
        test.addSmartAlbum("New", [rule("filePath", "contains", "/new/")])
        test.addSmartAlbum("Folder", [rule("filePath", "contains", "/Volumes/photos/library/new/")])
        let run = try test.run()
        #expect(run.report.collections.dropFirst().map { $0.differences.map(\.reason) } == [[.moved], [.moved]])
        let answer = try test.check(run)
        expectPassed(answer)
        #expect(answer.checks.flatMap(\.notChecked).isEmpty)
    }

    /// LightCraft shows no deleted photos, chidori shows the only one that it has.
    @Test func aDeletedPhotoIsADifferenceAndNoMistake() throws {
        let (test, _) = try makeTest()
        test.photos[2].isDeleted = true
        test.photos[2].path = "/Volumes/photos/library/only here.jpg"
        test.addSmartAlbum("Family", [rule("keywords", "is", "Family")])
        let run = try test.run()
        #expect(run.report.collections[1].differences.map(\.reason) == [.hidden])
        try expectPassed(test.check(run))
    }

    /// Photos and smart collections with every rule that the check knows, and one that it doesn't.
    private func addCollections(_ test: TestTakeover) throws -> (known: [UInt64], unknown: UInt64) {
        test.add("library/plain.jpg", captured: "2019-07-14T12:00:00")
        try test.addItem("library/plain.jpg", captured: "2019-07-14T12:00:00")
        let rules: [[String: Any]] = [
            rule("label", "is", "to print"), rule("label", "isNot", "none"), rule("flag", "is", "rejected"), rule("keywords", "is", "Rome"),
            rule("keywords", "startsWith", "places"), rule("keywords", "contains", "fam"), rule("keywords", "notContains", "place"),
            rule("keywords", "isEmpty"), rule("keywordCount", "gte", 1), rule("filePath", "contains", "Rome"),
            rule("filePath", "notContains", "/Volumes/photos/library/Rome/"), group("none", [rule("label", "is", "red"), rule("flag", "is", "reject")]),
        ]
        var known = rules.enumerated().map { test.addSmartAlbum("Rule \($0)", [$1]) }
        known.append(test.addSmartAlbum("Nested", match: "any", [rule("album", "is", Int(known[0])), rule("album", "isNot", Int(known[5]))]))
        known.append(test.addSmartAlbum("Filter", nil, filter: ["labels": ["red", "blue"], "flag": "reject", "keyword": "PLACES"]))
        return (known, test.addSmartAlbum("Date", [rule("captureDate", "is", "2019")]))
    }

    @Test func theRulesOfSmartCollectionsAreWorkedOutOnceMore() throws {
        let (test, _) = try makeTest()
        let (known, unknown) = try addCollections(test)
        let run = try test.run()
        let answer = try test.check(run)
        expectPassed(answer)
        // Nobody has to believe that these were checked.
        let number = try #require(try run.collection(unknown).id)
        #expect(answer.checks.flatMap(\.notChecked) == ["Date (number \(number)): it has a rule “captureDate is”, which this check doesn't know"])
        #expect(answer.text.hasPrefix("PASSED, BUT 1 OF 16 SMART COLLECTIONS WERE NOT CHECKED."))

        // The opposite rules, one collection at a time.
        let after = try Data(contentsOf: run.after)
        for album in known {
            let id = try #require(try run.collection(album).id)
            try change(run, #"UPDATE smart_collections SET rules = '{"not":' || rules || '}' WHERE id = \#(id)"#)
            let answer = try test.check(run)
            #expect(!answer.passed && answer.text.contains("(number \(id)): its rules in chidori are wrong for "), "\(answer.text)")
            try after.write(to: run.after)
        }
    }

    /// More of them than a number in SQLite has bits.
    @Test func anyNumberOfTextsInRulesAboutPathsIsWorkedOut() throws {
        let (test, _) = try makeTest()
        test.addSmartAlbum("Many", match: "any", (0..<70).map { rule("filePath", "contains", "nowhere \($0)") })
        let last = test.addSmartAlbum("Last", [rule("filePath", "contains", "Rome")])
        let run = try test.run()
        let answer = try test.check(run)
        expectPassed(answer)
        #expect(answer.checks.flatMap(\.notChecked) == ["Many (number 2): no photo that both programs have is in it"])

        let id = try #require(try run.collection(last).id)
        try change(run, #"UPDATE smart_collections SET rules = '{"not":' || rules || '}' WHERE id = \#(id)"#)
        let failed = try test.check(run)
        #expect(!failed.passed && failed.text.contains("(number \(id)): its rules in chidori are wrong for "), "\(failed.text)")
    }

    /// The check works out each comparison itself, so it finds a rule with another number or comparison.
    @Test func aWrongNumberOfKeywordsIsFound() throws {
        let test = try TestTakeover()
        for count in 0...3 {
            test.add("library/\(count).jpg", keywords: Array(["Places|Rome", "Family", "Food"].prefix(count)))
            try test.addItem("library/\(count).jpg")
        }
        let rules: [(String, Any, wrong: [String])] = [
            ("is", 2, [#"{"keywordCount":1}"#, #"{"keywordCountTo":2}"#]), ("isNot", 2, [#"{"not":{"keywordCount":1}}"#]),
            ("gte", 2, [#"{"keywordCountFrom":1}"#, #"{"keywordCountAbove":2}"#]), ("lte", 2, [#"{"keywordCountTo":1}"#, #"{"keywordCountBelow":2}"#]),
            ("gt", 1, [#"{"keywordCountAbove":0}"#, #"{"keywordCountFrom":1}"#]), ("lt", 2, [#"{"keywordCountBelow":3}"#, #"{"keywordCountTo":2}"#]),
            ("between", [1, 2], [#"{"keywordCountFrom":1,"keywordCountTo":3}"#, #"{"keywordCountFrom":2,"keywordCountTo":2}"#]),
            ("gt", 1.5, [#"{"keywordCountAbove":2}"#]), ("lte", 1.5, [#"{"keywordCountTo":2}"#]),
        ]
        let albums = rules.enumerated().map { test.addSmartAlbum("Rule \($0)", [rule("keywordCount", $1.0, $1.1)]) }
        let run = try test.run()
        let answer = try test.check(run)
        expectPassed(answer)
        #expect(answer.checks.flatMap(\.notChecked).isEmpty, "\(answer.text)")
        let after = try Data(contentsOf: run.after)
        for ((comparison, value, wrong), album) in zip(rules, albums) {
            let id = try #require(try run.collection(album).id)
            for wrong in wrong {
                try change(run, "UPDATE smart_collections SET rules = '\(wrong)' WHERE id = \(id)")
                let answer = try test.check(run)
                #expect(
                    !answer.passed && answer.text.contains("(number \(id)): its rules in chidori are wrong for "),
                    "\(comparison) \(value) as \(wrong): \(answer.text)")
                try after.write(to: run.after)
            }
        }
        // chidori can't open these, so they aren't right either.
        let id = try #require(try run.collection(albums[0]).id)
        for wrong in [#"{"keywordCount":2.5}"#, #"{"keywordCount":true}"#] {
            try change(run, "UPDATE smart_collections SET rules = '\(wrong)' WHERE id = \(id)")
            #expect(try !test.check(run).passed, "\(wrong)")
            try after.write(to: run.after)
        }
    }

    /// He decides by these numbers whether a collection is right.
    @Test func theCheckCountsTheDifferencesOfSmartCollectionsItself() throws {
        let (test, _) = try makeTest()
        let run = try test.run()
        #expect(run.report.collections[0].differences.map(\.fewer) == [1])
        try changeReport(run) { report in
            let collection = try #require((report["collections"] as? NSMutableArray)?.firstObject as? NSMutableDictionary)
            collection["differences"] = [] as [Any]
        }
        let answer = try test.check(run)
        #expect(!answer.passed && answer.text.contains("the report says that chidori finds 0 more and 0 fewer of 2 photos, but it is 0 more and 1 fewer of 2"), "\(answer.text)")
    }

    // MARK: - The rest

    /// Both programs agree that the photo is this one, but it has another name or size than in LightCraft.
    @Test(arguments: ["display_name = 'x.jpg', canonical_name = 'x.jpg'", "file_size = 1"])
    func aMovedPhotoHasTheSameNameAndSize(_ change: String) throws {
        let (test, items) = try makeTest()
        test.includesMoved = true
        let run = try test.run()
        try expectPassed(test.check(run))
        for file in ["before.sqlite", "after.sqlite"] { try self.change(run, in: file, "UPDATE media_items SET \(change) WHERE id = \(items[3])") }
        let answer = try test.check(run)
        #expect(!answer.passed && answer.text.contains("was taken for a moved photo, but has another name or size"))
    }

    @Test func aPhotoThatWasTakenForAMovedOneIsComparedAgain() throws {
        let (test, _) = try makeTest()
        test.includesMoved = true
        let run = try test.run()
        try expectPassed(test.check(run))
        try changeReport(run) { report in
            let moved = try #require((report["moved"] as? NSMutableArray)?.firstObject as? NSMutableDictionary)
            moved["itemID"] = 1
        }
        #expect(try !test.check(run).passed)
    }

    private func changeReport(_ run: TestTakeover.Run, _ body: (NSMutableDictionary) throws -> Void) throws {
        let file = run.folder.appending(path: "report.json")
        let report = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: file), options: .mutableContainers) as? NSMutableDictionary)
        try body(report)
        try JSONSerialization.data(withJSONObject: report).write(to: file)
    }

    /// The program itself refuses such a collection, but one of an earlier run can turn out to be wrong.
    @Test func wrongRulesFailTheCheckAndRulesWithoutPhotosAreNotChecked() throws {
        let (test, _) = try makeTest()
        test.addSmartAlbum("Purple", [rule("label", "is", "purple")])
        let run = try test.run()
        let answer = try test.check(run)
        expectPassed(answer)
        #expect(answer.checks.flatMap(\.notChecked) == ["Purple (number 2): no photo that both programs have is in it"])
        #expect(answer.text.contains("NOT CHECKED COMPLETELY: The rules of the smart collections") && answer.text.hasPrefix("PASSED, BUT 1 OF 2 SMART"))
        try changeReport(run) { report in
            let collection = try #require((report["collections"] as? NSMutableArray)?.firstObject as? NSMutableDictionary)
            collection["differences"] = [["reason": "wrongTranslation", "more": 1, "fewer": 0, "paths": []] as [String: Any]]
        }
        let failed = try test.check(run)
        #expect(!failed.passed && failed.text.hasPrefix("FAILED") && failed.text.contains("Colors > Red (number 1): its rules in chidori are wrong"))
    }

    /// Such as after a wrong mount point. Then every comparison is right, because there is nothing to compare.
    @Test func aRunWithoutAnyPhotoOfBothProgramsFails() throws {
        let (test, _) = try makeTest()
        test.mountPoints = ["/Volumes/photo"]
        let answer = try test.check(test.run())
        #expect(!answer.passed && answer.text.contains("Is the mount point right?"))
    }

    // MARK: - Numbers of keywords

    /// chidori's settings remember the keywords used last, and the one for ⇧K, by their numbers.
    @Test(arguments: [true, false])
    func afterGoingBackNoKeywordGetsTheNumberOfAnotherOne(_ hadKeywords: Bool) throws {
        let (test, items) = try makeTest()
        if !hadKeywords {
            // As if he had never made one.
            try test.change { try $0.execute(sql: "DELETE FROM media_item_keywords; DELETE FROM keywords; DELETE FROM sqlite_sequence WHERE name = 'keywords'") }
        }
        let original = try files(test)["chidori/catalog.sqlite"]
        let run = try test.run()
        try expectPassed(test.check(run))
        _ = try swap(test, run).putInPlace()
        try test.give(items[2], [["Later"]])
        let numbers = try test.change { try Set(TestTakeover.keywordPaths($0).keys) }
        _ = try swap(test, run).goBack()
        #expect(try files(test)["chidori/catalog.sqlite"] == original)
        for number in 1...20 { try test.give(items[2], [["Other \(number)"]]) }
        let old = try test.change { try TestTakeover.keywordPaths($0) }
        let same = hadKeywords ? ["Mine"] : []
        #expect(old.filter { numbers.contains($0.key) }.map(\.value) == same)
        // Another run makes others too.
        #expect(try DatabaseQueue(path: test.run().after.path).read { try TestTakeover.keywordPaths($0) }.filter { numbers.contains($0.key) }.map(\.value) == same)
    }

    // MARK: - Refusing

    @Test func onlyACheckedRunOfTheUnchangedCatalogIsPutInPlace() throws {
        let (test, item) = try makeTest()
        let run = try test.run()
        func expectRefused(_ expected: SwapRefusal, openPrograms: @escaping () -> [String] = { [] }, sourceLocation: SourceLocation = #_sourceLocation) throws {
            let before = try files(test)
            #expect(refusal { try swap(test, run, openPrograms: openPrograms).putInPlace() } == expected, sourceLocation: sourceLocation)
            #expect(try files(test) == before, sourceLocation: sourceLocation)
        }
        try expectRefused(.notChecked)
        #expect(refusal { try swap(test, run).goBack() } == .notInPlace)
        try expectPassed(test.check(run))
        try expectRefused(.programsOpen(["chidori"]), openPrograms: { ["chidori"] })
        #expect(refusal { try swap(test, run, openPrograms: { ["chidori"] }).goBack() } == .programsOpen(["chidori"]))
        #expect(refusal { try CatalogSwap(catalog: test.catalog, run: test.folder, openPrograms: { [] }).putInPlace() } == .notARun)

        for name in ["after.sqlite", "taken.sqlite", "before.sqlite", "leave-out.txt"] {
            let file = run.folder.appending(path: name), whole = try Data(contentsOf: file)
            try (whole + [0]).write(to: file)
            try expectRefused(.changedSinceTheCheck(name))
            try whole.write(to: file)
        }
        // chidori was used since. The change is still in its log.
        do {
            let catalog = try test.open()
            _ = try catalog.setMediaItemColorLabels(catalog.mediaItems(ids: [item[2]]), label: .yellow)
        }
        try expectRefused(.catalogChanged)
        #expect(try TestTakeover.annotations(test.catalog)[item[2]]?.label == .yellow)
    }

    /// chidori's own backups are what is left if both catalogs turn out to be wrong.
    @Test func aRunIsPutInPlaceOnlyAfterAFreshBackup() throws {
        let (test, _) = try makeTest()
        let run = try test.run(), backups = test.base.appending(path: "backups", directoryHint: .isDirectory)
        try expectPassed(test.check(run))
        try FileManager.default.createDirectory(at: backups, withIntermediateDirectories: false)
        let before = try files(test)
        func place(_ backups: URL) throws -> URL {
            try CatalogSwap(catalog: test.catalog, run: run.folder, backups: backups, openPrograms: { [] }).putInPlace()
        }
        func addBackup(hoursAgo hours: Double, _ ending: String = "") throws -> String {
            let name = CatalogBackupName(time: .now - hours * 3_600, catalogNumber: 1, annotationCount: 3).fileName
            try Data().write(to: backups.appending(path: name + ending))
            return name
        }
        #expect(refusal { try place(backups) } == .noBackup(folder: backups.path))
        #expect(throws: CocoaError.self) { try place(test.base.appending(path: "not connected")) }
        #expect(try files(test) == before)
        _ = try addBackup(hoursAgo: 60)
        let newest = try addBackup(hoursAgo: 30)
        // It hasn't fully arrived.
        _ = try addBackup(hoursAgo: 1, ".\(UUID().uuidString).unfinished")
        #expect(refusal { try place(backups) } == .oldBackup(newest, hours: 30))
        _ = try addBackup(hoursAgo: 23)
        #expect(try place(backups).lastPathComponent == "chidori before LightCraft run-1")
    }

    /// Whatever its name is.
    @Test func whileAnotherProgramHasTheCatalogOpenNothingIsMoved() throws {
        let (test, _) = try makeTest()
        let run = try test.run()
        try expectPassed(test.check(run))
        for isInPlace in [false, true] {
            let program = try TakeoverRunTests.OtherProgram(test, "SELECT count(*) FROM volumes")
            let before = try files(test)
            #expect(throws: TakeoverRefusal.catalogOpen) { try isInPlace ? swap(test, run).goBack() : swap(test, run).putInPlace() }
            #expect(try files(test) == before)
            try program.quit()
            if !isInPlace {
                _ = try swap(test, run).putInPlace()
                _ = try test.open()
            }
        }
    }

    /// The disk can be full, or a folder can't be written to.
    @Test func ifAMoveFailsEverythingGoesBackToItsPlace() throws {
        let (test, _) = try makeTest()
        let first = try test.run()
        try expectPassed(test.check(first))
        _ = try swap(test, first).putInPlace()
        _ = try test.open()
        let second = try test.run()
        try expectPassed(test.check(second))
        let before = try files(test)
        // `taken.sqlite` can't be moved out of it.
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: test.folder.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: test.folder.path) }
        #expect(throws: CocoaError.self) { try swap(test, second).putInPlace() }
        #expect(try files(test) == before)
        #expect(throws: CocoaError.self) { try swap(test, first).goBack() }
        #expect(try files(test) == before)
    }

    // MARK: - The report

    @Test func theReportSaysWhatWasTakenThenWhatWasNotThenWhatToDecide() throws {
        let (test, _) = try makeTest()
        test.addSmartAlbum("Stars", [rule("rating", "is", 5)])
        test.addSmartAlbum("Purple", [rule("label", "is", "purple")])
        let text = try test.run().report.text
        let places = try [
            "1. WHAT WAS TAKEN", "3 dates of import", "2. WHAT WASN'T TAKEN, AND WHY", "1 gone: chidori knows the folder", "  Stars: ",
            "library/Rome/2.jpg: red in LightCraft, stays green", "library/later, red: not given", "KEEP THE LIGHTCRAFT LIBRARY",
            "3. WHAT YOU HAVE TO DECIDE", "NOBODY KNOWS YET whether they find the same\n  Purple", "library/moved.jpg → library/new/moved.jpg",
            "leave-out.txt", "4. WHAT COMES NEXT", "just take-over-check", "just take-over place", "just take-over back", "5. LISTS TO LOOK AT",
            "Family — 3, new",
        ].map { line in try #require(text.range(of: line), "\(line) isn't in\n\(text)").lowerBound }
        #expect(places == places.sorted())
    }

    @Test func longListsAreShortenedInTheTextAndWholeInTheData() throws {
        let test = try TestTakeover()
        test.listed = (100..<200).map { "Numbers|\($0)" }
        let run = try test.run()
        let text = try String(contentsOf: run.folder.appending(path: "report.txt"), encoding: .utf8)
        #expect(text.contains("Numbers|118 — 0, new\n  … and 81 more, in report-complete.txt\n") && !text.contains("Numbers|119"))
        let complete = try String(contentsOf: run.folder.appending(path: "report-complete.txt"), encoding: .utf8)
        #expect(complete.contains("Numbers|199 — 0, new\n") && !complete.contains(" more, in "))
        let report = try JSONSerialization.jsonObject(with: Data(contentsOf: run.folder.appending(path: "report.json"))) as? [String: Any]
        #expect((report?["keywords"] as? [Any])?.count == 101)
    }
}
