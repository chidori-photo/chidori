// Covers no feature file: the takeover from LightCraft isn't part of the app (#470).
import ChidoriDomain
import ChidoriPersistence
import Foundation
import GRDB
import Testing
@testable import LightCraftTakeover

@Suite struct TakeoverRunTests {
    private func makeTest() throws -> (TestTakeover, item: Int64) {
        let test = try TestTakeover()
        let item = try test.addItem("library/1.jpg")
        test.add("library/1.jpg", keywords: ["Places|Rome", "Family"], label: .red, flag: .reject)
        return (test, item)
    }

    /// The catalog and its log. SQLite writes to its third file, `-shm`, even if it only reads.
    private func catalogFiles(_ test: TestTakeover) throws -> [Data?] {
        ["", "-wal"].map { try? Data(contentsOf: URL(filePath: test.catalog.path + $0)) }
    }

    /// Gives the item a green label that is still in the log, as after a crash. Another connection
    /// holds it there.
    private func labelInLog(_ item: Int64, _ test: TestTakeover) throws {
        let folder = test.catalog.deletingLastPathComponent(), kept = test.base.appending(path: "kept")
        do {
            let catalog = try test.open()
            _ = try catalog.setMediaItemColorLabels(catalog.mediaItems(ids: [item]), label: .green)
            try FileManager.default.copyItem(at: folder, to: kept)
        }
        try FileManager.default.removeItem(at: folder)
        try FileManager.default.moveItem(at: kept, to: folder)
        try #require(try catalogFiles(test)[1]?.isEmpty == false)
    }

    /// Another program that has opened the catalog, done something, and waits for the next command.
    final class OtherProgram {
        private let process = Process()
        private let commands = Pipe()

        init(_ test: TestTakeover, _ sql: String) throws {
            let answers = Pipe()
            process.executableURL = URL(filePath: "/usr/bin/sqlite3")
            process.arguments = [test.catalog.path]
            process.standardInput = commands
            process.standardOutput = answers
            try process.run()
            try commands.fileHandleForWriting.write(contentsOf: Data((sql + ";\n.print done\n").utf8))
            var text = ""
            while !text.contains("done") {
                text += String(decoding: try #require(try answers.fileHandleForReading.read(upToCount: 1)), as: UTF8.self)
            }
        }

        deinit { if process.isRunning { process.terminate() } }

        func quit() throws {
            try commands.fileHandleForWriting.close()
            process.waitUntilExit()
        }
    }

    // MARK: - The files

    @Test func onlyTheCopyIsChanged() throws {
        let (test, item) = try makeTest()
        try labelInLog(item, test)
        let before = try catalogFiles(test)
        let run = try test.run()
        #expect(try catalogFiles(test) == before)
        #expect(try TestTakeover.annotations(run.folder.appending(path: "before.sqlite"))[item] == .init(label: .green))
        #expect(try run.annotations()[item] == .init(label: .green, rating: -1, keywords: ["Places|Rome", "Family"]))
        #expect(try Set(FileManager.default.contentsOfDirectory(atPath: run.folder.path)) == [
            "before.sqlite", "after.sqlite", "photos.sqlite", "taken.sqlite", "report.json", "report.txt", "report-complete.txt", "library", "leave-out.txt",
        ])
    }

    /// Such as one that was put there by hand. chidori itself leaves both files when it quits.
    @Test func aCatalogWithoutItsLogsIsRefusedUntilChidoriWasStartedOnce() throws {
        let (test, item) = try makeTest()
        _ = try test.open()
        for suffix in ["-wal", "-shm"] { try FileManager.default.removeItem(atPath: test.catalog.path + suffix) }
        let before = try catalogFiles(test)
        #expect(refusal { try test.run() } == .catalogWithoutLogs)
        #expect(try catalogFiles(test) == before)
        _ = try test.open()
        #expect(try test.run().annotations()[item]?.label == .red)
    }

    /// chidori is started while the copy is made, changes something, and moves its log into the catalog.
    @Test(arguments: [false, true])
    func aCopyIsTheCatalogOfOneMomentOrRefused(_ staysOpen: Bool) throws {
        let (test, item) = try makeTest()
        try test.change { try $0.execute(sql: """
            WITH numbers(n) AS (SELECT 1 UNION ALL SELECT n + 1 FROM numbers WHERE n < 2000)
            INSERT INTO media_items (folder_id, kind, display_name, canonical_name, file_size, modified_at, date_added)
            SELECT 1, 'photo', n || '.png', n || '.png', n, n, 1 FROM numbers
            """) }
        try labelInLog(item, test)
        func file(_ name: String) -> URL { test.base.appending(path: name) }
        try copyCatalog(test.catalog, to: file("before"))

        var steps = 0
        var program: OtherProgram?
        func copy() throws {
            try copyCatalog(test.catalog, to: file("copy"), pagesPerStep: 20) {
                steps += 1
                guard steps == 3 else { return }
                program = try OtherProgram(test, """
                    UPDATE media_items SET color_label = 'red', canonical_name = 'x' || canonical_name;
                    PRAGMA wal_checkpoint(TRUNCATE)
                    """)
                if !staysOpen { try program?.quit() }
            }
        }
        if staysOpen {
            #expect(refusal(copy) == .catalogOpen)
        } else {
            try copy()
            #expect(try Data(contentsOf: file("copy")) == Data(contentsOf: file("before")))
        }
        #expect(steps > 5)
        try program?.quit()
        // The other program did write.
        try copyCatalog(test.catalog, to: file("after"))
        #expect(try TestTakeover.annotations(file("after"))[item]?.label == .red)
    }

    @Test(arguments: [
        // An index that still has the old name of a photo.
        """
        PRAGMA writable_schema = ON;
        CREATE TEMP TABLE kept AS SELECT * FROM main.sqlite_schema WHERE name = 'idx_media_items_folder_name';
        DELETE FROM main.sqlite_schema WHERE name = 'idx_media_items_folder_name';
        PRAGMA writable_schema = RESET;
        UPDATE media_items SET display_name = '2.jpg', canonical_name = '2.jpg';
        PRAGMA writable_schema = ON;
        INSERT INTO main.sqlite_schema SELECT type, name, tbl_name, rootpage, sql FROM kept;
        PRAGMA writable_schema = RESET
        """,
        // A photo in a folder that isn't there.
        "PRAGMA foreign_keys = OFF; UPDATE media_items SET folder_id = 99",
    ])
    func aCatalogThatContradictsItselfIsRefused(_ sql: String) throws {
        let (test, _) = try makeTest()
        try OtherProgram(test, sql).quit()
        #expect(try test.change { try String.fetchAll($0, sql: "PRAGMA quick_check") } == ["ok"])
        #expect(refusal { try test.run() } == .catalogDamaged)
    }

    @Test func theFolderForTheRunsCannotBeInTheLibrary() throws {
        let (test, _) = try makeTest()
        try test.writeLibrary()
        let names = try FileManager.default.subpathsOfDirectory(atPath: test.library.path)
        let takeover = Takeover(
            library: test.library, catalog: test.catalog, folder: test.library.appending(path: "a/runs"), mountPoints: test.mountPoints)
        #expect(throws: LibraryRefusal.copyInsideLibrary) { try takeover.run(openPrograms: { [] }) }
        #expect(try FileManager.default.subpathsOfDirectory(atPath: test.library.path) == names)
    }

    /// A library that LightCraft itself has made, with changes in the log.
    @Test func aRealLibraryIsTakenOver() throws {
        let test = try TestTakeover(), files = try TestLibrary(.snapshot)
        try files.writeLog([
            #"{"op":"setLabel","id":3,"label":"blue"}"#, #"{"op":"setMeta","id":2,"meta":{"keywords":["Dinner"]}}"#,
        ])
        try files.write("x", to: "catalog.snap.v14-10")
        try test.change { try $0.execute(sql: """
            UPDATE folders SET display_name = 'lightcraft-example', display_path = 'lightcraft-example', canonical_key = 'lightcraft-example'
            """) }
        for folder in ["Photos", "Photos/2019", "Photos/2019/Rome", "Photos/2020"] { try test.addFolder("lightcraft-example/" + folder) }
        let photos = "lightcraft-example/Photos/"
        let arch = try test.addItem(photos + "2019/Rome/arch.png", size: 2_882)
        let cafe = try test.addItem(photos + "2019/Rome/cafe\u{301}.png", size: 2_926)
        let tower = try test.addItem(photos + "2019/tower.png", size: 2_427, 32, 32)
        let dog = try test.addItem(photos + "2020/dog.png", size: 1_518, 20, 30)
        let before = try files.state()
        let takeover = Takeover(library: files.library, catalog: test.catalog, folder: test.folder, mountPoints: ["/tmp"])

        #expect(refusal { try takeover.run(openPrograms: { [] }) } == .keywordNames([
            .init(path: ["Cafe\u{301}"], reason: .changed(to: "Caf\u{E9}")),
        ]))
        try test.leaveOut("Cafe\u{301}")
        let (folder, report) = try takeover.run(openPrograms: { [] })
        let run = TestTakeover.Run(folder: folder, report: report)
        #expect(try run.annotations() == [
            arch: .init(label: .red, keywords: ["Places|Italy|Rome|Forum", "Family"]),
            cafe: .init(keywords: ["Dinner"]),
            tower: .init(label: .blue, rating: -1, keywords: ["Family|Rome"]),
            dog: .init(label: .purple, keywords: ["Say \"cheese\" \\ smile"]),
        ])
        #expect(try run.keywords().count == 11)
        let answer = try test.check(run)
        #expect(answer.passed, "\(answer.text)")
        // The virtual copy is found too. The deleted photo isn't there, and the browsed one is
        // outside of the root folder's folders that chidori has.
        #expect(report[.found].all == 5 && report[.gone].all == 2)
        #expect(report.labelNames.map(\.result) == [.given("To print"), .given("Send to Anna")])
        #expect(report.text.contains("1 copies from before LightCraft upgraded it"))
        #expect(try files.state() == before)
    }

    @Test func twoCopiesOfAnUnchangedCatalogHaveTheSameBytes() throws {
        let (test, item) = try makeTest()
        func copy(_ name: String) throws -> Data {
            let file = test.base.appending(path: name)
            try copyCatalog(test.catalog, to: file)
            return try Data(contentsOf: file)
        }
        let first = try copy("1")
        #expect(try copy("2") == first)
        try test.give(item, [["Rome"]])
        #expect(try copy("3") != first)
    }

    @Test func aCatalogWithAnotherNumberIsRefusedAndNotUpgraded() throws {
        let (test, _) = try makeTest()
        let number = CatalogDatabase.catalogNumber
        try test.change { try $0.execute(sql: "DELETE FROM grdb_migrations WHERE identifier LIKE 'v\(number)!_%' ESCAPE '!'") }
        #expect(refusal { try test.run() } == .otherCatalogNumber(number - 1, expected: number))
        try test.change { try $0.execute(sql: "INSERT INTO grdb_migrations VALUES ('v\(number)_x'), ('v\(number + 1)_y')") }
        #expect(refusal { try test.run() } == .otherCatalogNumber(number + 1, expected: number))
        #expect(try test.change { try Int.fetchOne($0, sql: "SELECT count(*) FROM grdb_migrations") } == number + 1)
        // The same number, but another change.
        try test.change { try $0.execute(sql: "DELETE FROM grdb_migrations WHERE identifier = 'v\(number + 1)_y'") }
        #expect(throws: CatalogError.unknownMigrations) { try test.run() }
        #expect(test.runFolders.isEmpty)
    }

    @Test func aFileThatIsNoCatalogIsRefused() throws {
        let (test, _) = try makeTest()
        try FileManager.default.removeItem(at: test.catalog.deletingLastPathComponent())
        #expect(refusal { try test.run() } == .notACatalog)
        #expect(!FileManager.default.fileExists(atPath: test.catalog.path))
        try FileManager.default.createDirectory(at: test.catalog.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 7, count: 5_000).write(to: test.catalog)
        #expect(refusal { try test.run() } == .catalogDamaged)
    }

    @Test func nothingHappensWhileAProgramIsOpen() throws {
        let (test, _) = try makeTest()
        #expect(refusal { try test.run(openPrograms: ["chidori"]) } == .programsOpen(["chidori"]))
        #expect(!FileManager.default.fileExists(atPath: test.folder.path))

        // Another program opens the catalog while the library is read, whatever its name.
        var program: OtherProgram?
        #expect(refusal {
            try test.run { if $0 == .readingLibrary { program = try OtherProgram(test, "SELECT count(*) FROM volumes") } }
        } == .catalogOpen)
        try program?.quit()

        // LightCraft holds this lock while it has the library open.
        try test.writeLibrary()
        let lock = Darwin.open(test.library.appending(path: "catalog.lock").path, O_RDONLY)
        defer { close(lock) }
        try #require(flock(lock, LOCK_EX | LOCK_NB) == 0)
        // The test's library is written anew for each run, into the same file.
        let takeover = Takeover(library: test.library, catalog: test.catalog, folder: test.folder, mountPoints: test.mountPoints)
        #expect(throws: LibraryRefusal.isOpen) { try takeover.run(openPrograms: { [] }) }
        #expect(flock(lock, LOCK_UN) == 0)
        _ = try takeover.run(openPrograms: { [] })
    }

    @Test func anInterruptedRunLeavesNothing() throws {
        struct Stop: Error {}
        let (test, item) = try makeTest()
        let before = try Data(contentsOf: test.catalog)
        for step in [Takeover.Step.copyingCatalog, .matching, .writing, .finishing] {
            // The last time that it is called for this step: "writing" is then after the last batch.
            var calls = 0
            _ = try test.run { if $0 == step { calls += 1 } }
            var left = calls
            #expect(throws: Stop.self) {
                try test.run {
                    if $0 == step { left -= 1 }
                    if left == 0 { throw Stop() }
                }
            }
        }
        #expect(test.runFolders == ["run-1", "run-2", "run-3", "run-4"])
        // The Mac was turned off, so nobody could remove this one.
        let half = test.folder.appending(path: "run-5-unfinished")
        try FileManager.default.createDirectory(at: half, withIntermediateDirectories: false)
        try Data([1]).write(to: half.appending(path: "after.sqlite"))
        let run = try test.run()
        #expect(test.runFolders == ["run-1", "run-2", "run-3", "run-4", "run-5"])
        #expect(try run.annotations()[item]?.label == .red)
        #expect(try Data(contentsOf: test.catalog) == before)
        // None of them was put in place, so nothing is remembered.
        #expect(!FileManager.default.fileExists(atPath: test.folder.appending(path: "taken.sqlite").path))
    }

    @Test func twoRunsCannotUseTheFolderAtOnce() throws {
        let (test, _) = try makeTest()
        _ = try test.run { step in
            guard step == .matching else { return }
            #expect(refusal { try test.run() } == .anotherRun)
        }
        #expect(test.runFolders == ["run-1"])
    }

    // MARK: - Running again

    @Test func aSecondRunBringsBackNothingThatWasRemovedSince() throws {
        let (test, item) = try makeTest()
        test.labelNames = [.red: "To print"]
        try test.putInPlace(test.run())
        do {
            let catalog = try test.open()
            let tree = try catalog.keywordTree()
            let family = try #require(tree.keywords.first { $0.name.text == "Family" })
            func items() throws -> [MediaItem] { try catalog.mediaItems(ids: [item]) }
            _ = try catalog.removeKeyword(family.id, from: items())
            _ = try catalog.setMediaItemColorLabels(items(), label: nil)
            _ = try catalog.setMediaItemRatings(items(), rating: .unrated)
            _ = try catalog.setLabelName(nil, for: .red)
        }
        // The same file with a new record, such as after importing it again.
        test.add("library/1.JPG", keywords: ["Family"], label: .red, flag: .reject)
        let run = try test.run()
        #expect(try run.annotations()[item] == .init(keywords: ["Places|Rome"]))
        #expect(run.report[.takenBefore].all == 1 && run.report.decidedBefore == 1)
        #expect(run.report.labelNames.map(\.result) == [.takenBefore])
        #expect(try CatalogDatabase(path: run.after.path).labelNames()[.red] == nil)
        // Not even without the first record.
        test.photos.removeFirst()
        #expect(try test.run().annotations()[item] == .init(keywords: ["Places|Rome"]))
    }

    /// It was in both programs. Its removal is as good as that of one that the first run gave.
    @Test func whatChidoriHadAlreadyIsNotBroughtBackEither() throws {
        let test = try TestTakeover()
        let item = try test.addItem("library/1.jpg", label: .green, rating: 3, keywords: [["Rome"]])
        test.add("library/1.jpg", keywords: ["Rome"], label: .red, flag: .reject)
        try test.putInPlace(test.run())
        try test.change { try $0.execute(sql: "DELETE FROM media_item_keywords; UPDATE media_items SET color_label = NULL, rating = 0") }
        #expect(try test.run().annotations()[item] == Annotations())
    }

    @Test func aSecondRunTakesPhotosThatWereIndexedSince() throws {
        let (test, item) = try makeTest()
        try test.addFolder("library/later", .notIndexed, knowsSubfolders: false)
        test.add("library/later/2.jpg", keywords: ["Places|Rome", "Family", "Places|Paris"], label: .blue)
        test.add("library/later/3.jpg", keywords: ["Friends|Anna"])
        let first = try test.run()
        #expect(first.report[.notIndexed].all == 2)
        try test.putInPlace(first)
        try test.change { try $0.execute(sql: "UPDATE folders SET index_state = 'indexed', last_checked_at = 1") }
        let second = try test.addItem("library/later/2.jpg"), third = try test.addItem("library/later/3.jpg")
        do {
            // Renamed, moved and deleted ones aren't created again.
            let catalog = try test.open()
            let ids = Dictionary(uniqueKeysWithValues: try catalog.keywordTree().keywords.map { ($0.name.text, $0.id) })
            _ = try catalog.renameKeyword(#require(ids["Rome"]), to: KeywordName("Roma"))
        }
        try test.change { try $0.execute(sql: """
            DELETE FROM media_item_keywords WHERE keyword_id = (SELECT id FROM keywords WHERE name = 'Family');
            DELETE FROM keywords WHERE name IN ('Family', 'Anna');
            DELETE FROM keywords WHERE name = 'Friends';
            """) }
        // New below one that has another name now, and below one that is gone.
        test.photos[1].keywords += ["Places|Rome|Forum", "Friends|Ben"]
        let run = try test.run()
        #expect(try run.keywords() == ["Places", "Places|Roma", "Places|Roma|Forum", "Places|Paris"])
        #expect(try run.annotations() == [
            item: .init(label: .red, rating: -1, keywords: ["Places|Roma"]),
            second: .init(label: .blue, keywords: ["Places|Roma", "Places|Paris", "Places|Roma|Forum"]), third: .init(),
        ])
        let removed = run.report.keywords.filter { $0.state == .removedInChidori }
        #expect(Set(removed.map { $0.path.joined(separator: "|") }) == ["Family", "Friends", "Friends|Anna", "Friends|Ben"])
        #expect(removed.reduce(0) { $0 + $1.skipped } == 3)
    }

    /// A photo that chidori couldn't show got no keywords, so there was nothing to remove.
    @Test func whatCouldNotBeGivenIsGivenLater() throws {
        let test = try TestTakeover()
        let item = try test.addItem("library/1.jpg", kind: .unsupported)
        test.add("library/1.jpg", keywords: ["Rome"], label: .red, flag: .reject)
        try test.putInPlace(test.run())
        try test.change { try $0.execute(sql: "UPDATE media_items SET kind = 'photo', color_label = NULL") }
        #expect(try test.run().annotations()[item] == .init(rating: -1, keywords: ["Rome"]))
    }

    @Test func aNumberThatBelongsToAnotherFileNowIsNotTaken() throws {
        let (test, _) = try makeTest()
        let other = try test.addItem("library/2.jpg")
        try test.putInPlace(test.run())
        test.photos[0].path = TestTakeover.volume + "library/2.jpg"
        let run = try test.run()
        #expect(run.report[.otherFileBefore].all == 1)
        #expect(try run.annotations()[other] == Annotations())
    }

    /// It has nothing of what the run gave, although the folder says that everything was taken.
    @Test func theCatalogFromBeforeTheLastRunIsRefused() throws {
        let test = try TestTakeover()
        // No keyword is new, and chidori goes on with the old catalog. So its IDs say nothing.
        let item = try test.addItem("library/1.jpg", keywords: [["Rome"]])
        test.add("library/1.jpg", keywords: ["Rome"], label: .red, flag: .reject)
        let old = test.base.appending(path: "old")
        try FileManager.default.copyItem(at: test.catalog.deletingLastPathComponent(), to: old)
        try test.putInPlace(test.run())
        #expect(try test.run().report[.takenBefore].all == 1)
        try FileManager.default.removeItem(at: test.catalog.deletingLastPathComponent())
        try FileManager.default.moveItem(at: old, to: test.catalog.deletingLastPathComponent())
        try test.addItem("library/2.jpg", keywords: [["Paris"]])
        #expect(refusal { try test.run() } == .notTheCatalogOfTheLastRun)

        try FileManager.default.removeItem(at: test.folder.appending(path: "taken.sqlite"))
        #expect(try test.run().annotations()[item] == .init(label: .red, rating: -1, keywords: ["Rome"]))
    }

    /// Otherwise what he has removed in chidori would come back.
    @Test func aCatalogIsRefusedWithoutWhatItsOwnRunHasLeft() throws {
        let (test, _) = try makeTest()
        try test.putInPlace(test.run())
        let second = try test.run(), third = try test.run()
        try test.putInPlace(second)
        let taken = test.folder.appending(path: "taken.sqlite")
        try FileManager.default.removeItem(at: taken)
        #expect(refusal { try test.run() } == .takenIsMissing)
        try FileManager.default.copyItem(at: third.folder.appending(path: "taken.sqlite"), to: taken)
        #expect(refusal { try test.run() } == .notTheCatalogOfTheLastRun)
        try FileManager.default.removeItem(at: taken)
        try FileManager.default.copyItem(at: second.folder.appending(path: "taken.sqlite"), to: taken)
        #expect(try test.run().report[.takenBefore].all == 1)
    }

    /// It has what the run gave, so nothing is given again.
    @Test func aBackupThatChidoriMadeSinceTheLastRunIsNotRefused() throws {
        let (test, _) = try makeTest()
        try test.putInPlace(test.run())
        let backup = test.base.appending(path: "backup.sqlite")
        _ = try test.open().copyCatalog(toFileAtPath: backup.path)
        try FileManager.default.removeItem(at: test.catalog.deletingLastPathComponent())
        try FileManager.default.createDirectory(at: test.catalog.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: backup, to: test.catalog)
        #expect(try test.run().report[.takenBefore].all == 1)
    }
}
