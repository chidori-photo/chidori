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

        // The maintainer goes on, and a later run takes the folder that is indexed now.
        try test.change { try $0.execute(sql: "UPDATE media_items SET color_label = NULL WHERE id = \(items[0])") }
        try test.addFolder("library/later")
        let later = try test.addItem("library/later/3.jpg")
        let second = try test.run()
        try expectPassed(test.check(second))
        #expect(refusal { try swap(test, run).putInPlace() } == .alreadyInPlace)
        _ = try swap(test, second).putInPlace()
        #expect(try TestTakeover.annotations(test.catalog)[items[0]]?.label == nil)
        #expect(try TestTakeover.annotations(test.catalog)[later] == .init(label: .blue, keywords: ["Places|Paris"]))
        #expect(try TestTakeover.folderLabels(test.catalog)["library/later"] == .red)
        let before = try files(test)

        // And back, one after the other.
        #expect(refusal { try swap(test, run).goBack() } == .anotherRunInPlace)
        let after = try swap(test, second).goBack()
        #expect(after.lastPathComponent == "chidori with LightCraft run-2")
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

    @Test func aRunThatStartsCleanIsCheckedAndPutInPlace() throws {
        let (test, items) = try makeTest()
        let used = try test.open().createSmartCollection(named: CollectionName("Trial"), rules: RuleTree(.rejected), inFolder: nil)
        test.startsClean = true
        let first = try test.run()
        try expectPassed(test.check(first))
        _ = try swap(test, first).putInPlace()
        #expect(try TestTakeover.annotations(test.catalog)[items[1]] == .init(label: .red, rating: -1, keywords: ["Family"]))
        #expect(try TestTakeover.annotations(test.catalog)[items[2]] == .init())

        // Again, after a run that is in place.
        let second = try test.run()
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

    private func change(_ run: TestTakeover.Run, _ sql: String) throws {
        let queue = try DatabaseQueue(path: run.after.path)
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
        #expect(answer.checks.flatMap(\.notChecked) == ["Purple: no photo in it could be compared"])
        #expect(answer.text.contains("NOT CHECKED COMPLETELY: The rules of the smart collections") && answer.text.hasPrefix("PASSED"))
        try changeReport(run) { report in
            let collection = try #require((report["collections"] as? NSMutableArray)?.firstObject as? NSMutableDictionary)
            collection["differences"] = [["reason": "wrongTranslation", "more": 1, "fewer": 0, "paths": []] as [String: Any]]
        }
        let failed = try test.check(run)
        #expect(!failed.passed && failed.text.hasPrefix("FAILED") && failed.text.contains("Colors > Red: its rules in chidori are wrong"))
    }

    /// Such as after a wrong mount point. Then every comparison is right, because there is nothing to compare.
    @Test func aRunWithoutAnyPhotoOfBothProgramsFails() throws {
        let (test, _) = try makeTest()
        test.mountPoints = ["/Volumes/photo"]
        let answer = try test.check(test.run())
        #expect(!answer.passed && answer.text.contains("Is the mount point right?"))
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
        // Started while the files are compared.
        var asked = 0
        try expectRefused(.programsOpen(["chidori"]), openPrograms: {
            asked += 1
            return asked == 1 ? [] : ["chidori"]
        })
        #expect(asked == 2)
        #expect(refusal { try CatalogSwap(catalog: test.catalog, run: test.folder, openPrograms: { [] }).putInPlace() } == .notARun)

        for name in ["after.sqlite", "taken.sqlite", "before.sqlite"] {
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
