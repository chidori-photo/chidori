// Covers no feature file: the clean names for files on the NAS aren't part of the app (#970).
import ChidoriDomain
import ChidoriPersistence
import Foundation
import GRDB
import LightCraftTakeover
import Testing
@testable import CleanNames

/// From the log of the NAS to the new catalog, its check, and the way back.
@Suite struct ApplyAndCheckTests {
    private struct World {
        let nas: MadeUpNAS
        let run: MadeUpNAS.Run
        let photo: Int64
        let inside: Int64
    }

    /// A renamed photo in a renamed folder in a renamed folder, and things that stay.
    private func makeWorld(refusing refused: Set<String> = []) throws -> World {
        let nas = try MadeUpNAS()
        try nas.folder("Trip  1")
        try nas.folder(RealName("Trip  1/Day: 1"), shown: "DAY1~1")
        try nas.folder("Trip  1/Day: 1/deep")
        let photo = try #require(try nas.file(RealName("Trip  1/Day: 1/12:30.jpg"), shown: "A~1.JPG", hash: "a", label: .red))
        let inside = try #require(try nas.file("Trip  1/Day: 1/deep/stays.jpg"))
        try nas.file("Trip  10.jpg")
        _ = try nas.item("lost.jpg", in: nas.folderID("Trip  1"), isMissing: true)
        try nas.change { db in
            try db.execute(sql: """
                INSERT INTO keywords (name, canonical_name) VALUES ('Rome', 'rome');
                INSERT INTO media_item_keywords (item_id, keyword_id) VALUES (\(photo), 1);
                UPDATE folders SET color_label = 'blue' WHERE display_name = 'DAY1~1';
                PRAGMA user_version = 4711;
                """)
        }
        try nas.want("Trip  1", "Trip 1", isFolder: true)
        try nas.want("Trip  1/Day: 1", "Day 1", isFolder: true)
        try nas.want("Trip  1/Day: 1/12:30.jpg", "12-30.jpg")
        let run = try nas.prepare()
        try run.renameOnTheNAS(refusing: refused)
        return World(nas: nas, run: run, photo: photo, inside: inside)
    }

    @Test func onlyNamesChangeInTheCatalog() throws {
        let world = try makeWorld()
        #expect(try world.run.apply() == (1, 2, 0))
        let answer = try world.run.check()
        #expect(answer.passed, "\(answer.text)")
        let after = world.run.file("after.sqlite"), before = world.run.file("before.sqlite")
        let paths = try MadeUpNAS.paths(after)
        #expect(paths[world.photo] == "library/Trip 1/Day 1/12-30.jpg")
        #expect(paths[world.inside] == "library/Trip 1/Day 1/deep/stays.jpg")
        #expect(paths.values.contains("library/Trip  10.jpg") && paths.values.contains("library/Trip 1/lost.jpg"))
        #expect(try MadeUpNAS.rows(after, "SELECT canonical_name FROM media_items WHERE id = \(world.photo)") == ["12-30.jpg"])
        #expect(try MadeUpNAS.rows(after, "SELECT canonical_key FROM folders ORDER BY id")
            == ["library", "library/trip 1", "library/trip 1/day 1", "library/trip 1/day 1/deep"])
        for sql in [
            "SELECT id, folder_id, kind, capture_date, width, height, file_size, modified_at, date_added, hex(quick_hash), is_missing, color_label, rating FROM media_items",
            "SELECT id, parent_id, color_label, index_state, last_checked_at FROM folders", "SELECT * FROM media_item_keywords", "PRAGMA user_version",
        ] { #expect(try MadeUpNAS.rows(after, sql) == MadeUpNAS.rows(before, sql)) }
        #expect(try world.run.text("report-after.txt").contains("3 of 3 files and folders have their new names"))
    }

    @Test func whatWasntRenamedKeepsItsNameInTheCatalog() throws {
        let world = try makeWorld(refusing: ["Day: 1"])
        #expect(try world.run.apply() == (1, 1, 1))
        #expect(try world.run.check().passed)
        #expect(try MadeUpNAS.paths(world.run.file("after.sqlite"))[world.photo] == "library/Trip 1/DAY1~1/12-30.jpg")
        #expect(try world.run.text("report-after.txt").contains("Trip  1/Day: 1, because it was changed since it was listed"))
        // The rest was done later.
        try world.run.renameOnTheNAS()
        #expect(try world.run.apply() == (1, 2, 0))
        #expect(!FileManager.default.fileExists(atPath: world.run.file("check.json").path))
    }

    @Test func aLogThatDoesntFitIsRefused() throws {
        let world = try makeWorld()
        let log = try Data(contentsOf: world.run.log)
        for last in ["renamed", "undone"] {
            try world.run.renameOnTheNAS(last: last)
            #expect(throws: NamesRefusal.logUnfinished) { try world.run.apply() }
        }
        try log.dropLast().write(to: world.run.log)
        #expect(throws: NamesRefusal.logUnfinished) { try world.run.apply() }
        try Data("{}\n".utf8).write(to: world.run.log)
        #expect(throws: NamesRefusal.wrongFile("names.log")) { try world.run.apply() }
        try Data(String(decoding: log, as: UTF8.self).replacing(RenameLog.format, with: "clean names log 2").utf8).write(to: world.run.log)
        #expect(throws: NamesRefusal.wrongFile("names.log")) { try world.run.apply() }
        try world.run.renameOnTheNAS(refusing: ["Trip  1", "Day: 1", "12:30.jpg"])
        #expect(throws: NamesRefusal.nothingWasRenamed) { try world.run.apply() }
        try log.write(to: world.run.log)
        #expect(throws: NamesRefusal.wrongFile("names.log")) {
            try NamesRun.apply(run: world.run.folder, log: world.run.log, listingAfter: world.run.log)
        }
        // Another run has another number, also if it is about the same names.
        let second = try world.nas.prepare()
        #expect(throws: NamesRefusal.logOfAnotherRun) {
            try NamesRun.apply(run: second.folder, log: world.run.log, listingAfter: world.run.listingAfter)
        }
        #expect(throws: NamesRefusal.notARun) {
            try NamesRun.apply(run: world.nas.runs, log: world.run.log, listingAfter: world.run.listingAfter)
        }
        #expect(!FileManager.default.fileExists(atPath: second.file("after.sqlite").path))
    }

    @Test func aCopyWithOtherNamesIsRefused() throws {
        let world = try makeWorld()
        let queue = try DatabaseQueue(path: world.run.file("before.sqlite").path)
        try queue.write { try $0.execute(sql: "UPDATE media_items SET display_name = 'B~1.JPG' WHERE id = \(world.photo)") }
        try queue.close()
        #expect(throws: NamesRefusal.catalogDiffers) { try world.run.apply() }
        #expect(!FileManager.default.fileExists(atPath: world.run.file("after.sqlite").path))
    }

    // MARK: - In place and back

    @Test func theCopyIsPutInPlaceAndTakenBack() throws {
        let world = try makeWorld()
        let original = try Data(contentsOf: world.nas.catalog)
        try world.run.apply()
        #expect(throws: SwapRefusal.notChecked) { try world.run.swap().putInPlace() }
        #expect(try world.run.check().passed)
        let aside = try world.run.swap().putInPlace()
        #expect(aside.lastPathComponent == "chidori before clean names runs run-1")
        #expect(try MadeUpNAS.paths(world.nas.catalog)[world.photo] == "library/Trip 1/Day 1/12-30.jpg")
        #expect(try Data(contentsOf: aside.appending(path: "catalog.sqlite")) == original)
        #expect(try world.run.swap().goBack().lastPathComponent == "chidori with clean names runs run-1")
        #expect(try Data(contentsOf: world.nas.catalog) == original)
    }

    /// Each attempt has a folder of its own, so the first run in each is `run-1`. The folders can even have the same name.
    @Test(arguments: ["real 2", "more/runs"]) func attemptsAreToldApart(second: String) throws {
        let nas = try MadeUpNAS()
        let photo = try #require(try nas.file("a .jpg"))
        try nas.file("b .jpg")
        try nas.want("a .jpg", "a.jpg")
        func place(_ attempt: URL) throws -> (MadeUpNAS.Run, aside: URL) {
            let run = try nas.prepare(attempt: attempt)
            #expect(run.folder.lastPathComponent == "run-1")
            try run.renameOnTheNAS()
            try run.apply()
            #expect(try run.check().passed)
            return (run, try run.swap().putInPlace())
        }
        let (first, before) = try place(nas.runs)
        let label = "UPDATE media_items SET rating = 5 WHERE id = \(photo)"
        try nas.change { try $0.execute(sql: label) }
        // The second attempt is about what the first one has left.
        nas.things[0].path = RealName("a.jpg")
        nas.forgetWhatIsWanted()
        try nas.want("b .jpg", "b.jpg")
        let attempt = nas.base.appending(path: second, directoryHint: .isDirectory)
        // The folder of the first can only be in the way if it has the same name.
        let aside = nas.base.appending(path: "aside", directoryHint: .isDirectory)
        if attempt.lastPathComponent == "runs" { try FileManager.default.moveItem(at: before, to: aside) }
        let (other, otherBefore) = try place(attempt)
        #expect(otherBefore.lastPathComponent == "chidori before clean names \(attempt.lastPathComponent) run-1")
        let placed = try MadeUpNAS.paths(nas.catalog)
        #expect(Set(placed.values) == ["library/a.jpg", "library/b.jpg"])

        #expect(throws: SwapRefusal.anotherRunInPlace) { try first.swap().goBack() }
        #expect(try MadeUpNAS.paths(nas.catalog) == placed)
        #expect(try other.swap().goBack().lastPathComponent == "chidori with clean names \(attempt.lastPathComponent) run-1")
        #expect(try Set(MadeUpNAS.paths(nas.catalog).values) == ["library/a.jpg", "library/b .jpg"])
        #expect(try MadeUpNAS.rows(nas.catalog, "SELECT rating FROM media_items WHERE id = \(photo)") == ["5"])
        // Then it is the turn of the first one.
        if attempt.lastPathComponent == "runs" { try FileManager.default.moveItem(at: aside, to: before) }
        _ = try first.swap().goBack()
        #expect(try Set(MadeUpNAS.paths(nas.catalog).values) == ["library/a .jpg", "library/b .jpg"])
    }

    @Test func aCatalogThatWasChangedSinceIsntReplaced() throws {
        let world = try makeWorld()
        try world.run.apply()
        #expect(try world.run.check().passed)
        try world.nas.change { try $0.execute(sql: "UPDATE media_items SET rating = 5") }
        #expect(throws: SwapRefusal.catalogChanged) { try world.run.swap().putInPlace() }
    }

    @Test(arguments: ["after.sqlite", "renames.log", "listing-after.jsonl"])
    func whatWasChangedSinceTheCheckIsRefused(name: String) throws {
        let world = try makeWorld()
        try world.run.apply()
        #expect(try world.run.check().passed)
        try (Data(contentsOf: world.run.file(name)) + Data([0])).write(to: world.run.file(name))
        #expect(throws: SwapRefusal.changedSinceTheCheck(name)) { try world.run.swap().putInPlace() }
    }

    // MARK: - The check

    /// Changes the finished copy, or both, and returns what the check says about it.
    private func problems(_ world: World, _ sql: String, in names: [String] = ["after.sqlite"]) throws -> [String] {
        for name in names {
            let queue = try DatabaseQueue(path: world.run.file(name).path)
            try queue.writeWithoutTransaction { try $0.execute(sql: sql) }
            try queue.close()
        }
        return try problems(world)
    }

    private func problems(_ world: World) throws -> [String] {
        let answer = try world.run.check(), problems = answer.checks.flatMap(\.problems)
        #expect(answer.passed == problems.isEmpty, "\(answer.text)")
        return problems
    }

    @Test(arguments: [
        ("UPDATE media_items SET rating = 0 WHERE display_name = '12-30.jpg'", "1 rows of media_items are different in more than their names"),
        ("UPDATE media_items SET quick_hash = NULL WHERE quick_hash IS NOT NULL", "1 rows of media_items are different in more than their names"),
        ("UPDATE folders SET color_label = NULL", "1 rows of folders are different in more than their names"),
        ("UPDATE keywords SET name = 'Paris'", "1 rows of keywords are different in more than their names"),
        ("DELETE FROM media_item_keywords", "media_item_keywords has 0 rows instead of 1"),
        ("DELETE FROM media_items WHERE is_missing", "media_items has 3 rows instead of 4"),
        ("UPDATE media_items SET display_name = 'other.jpg', canonical_name = 'other.jpg' WHERE display_name = 'stays.jpg'",
         "stays.jpg is called other.jpg now, but wasn't renamed on the NAS"),
        ("UPDATE media_items SET display_name = '12-31.jpg', canonical_name = '12-31.jpg' WHERE display_name = '12-30.jpg'",
         "A~1.JPG is called 12-31.jpg now, but 12-30.jpg on the NAS"),
        ("UPDATE media_items SET display_name = 'A~1.JPG', canonical_name = 'a~1.jpg' WHERE display_name = '12-30.jpg'", "A~1.JPG still has its old name"),
        ("UPDATE media_items SET canonical_name = 'a~1.jpg' WHERE display_name = '12-30.jpg'", "12-30.jpg would be sorted and found by another name"),
        ("UPDATE folders SET display_path = 'library/Trip  1/Day 1/deep' WHERE display_name = 'deep'",
         "library/Trip  1/Day 1/deep isn't the path of the folder deep"),
        ("UPDATE folders SET canonical_key = 'library/trip  1/day 1/deep' WHERE display_name = 'deep'",
         "library/Trip 1/Day 1/deep would be found by another path"),
        ("PRAGMA user_version = 1", "it has another user_version"),
        ("CREATE TABLE more (id INTEGER)", "its tables are other ones"),
        ("PRAGMA foreign_keys = OFF; DELETE FROM keywords", "after.sqlite has a link to nothing: ('media_item_keywords'"),
    ]) func theCheckFindsAWrongCatalog(sql: String, problem: String) throws {
        let world = try makeWorld()
        try world.run.apply()
        let found = try problems(world, sql)
        #expect(found.contains { $0.hasPrefix(problem) }, "\(found)")
        #expect(throws: SwapRefusal.checkFailed) { try world.run.swap().putInPlace() }
    }

    @Test func theCheckFindsADamagedCatalog() throws {
        let world = try makeWorld()
        try world.run.apply()
        // An index that lacks a photo. Only the complete check compares it with the table.
        let file = world.run.file("after.sqlite")
        var data = try Data(contentsOf: file)
        let name = Data("stays.jpg".utf8)
        let positions = sequence(state: data.startIndex) { start in
            data.range(of: name, in: start..<data.endIndex).map { start = $0.upperBound; return $0 }
        }.map(\.self)
        // The name is in the table and in each index that has it.
        let last = try #require(positions.last)
        #expect(positions.count > 2)
        data.replaceSubrange(last, with: Data("stayz.jpg".utf8))
        try data.write(to: file)
        #expect(try problems(world).contains { $0.hasPrefix("after.sqlite is damaged") })
    }

    @Test(arguments: [
        // In the list after renaming: a new name that isn't there, a folder by this name, another file by it, one that is lost,
        // and an old name that is there too.
        ("listing-after.jsonl", #""name":"12-30.jpg""#, #""name":"12-31.jpg""#, "Trip  1/Day: 1/12:30.jpg isn't there anymore with its new name"),
        ("listing-after.jsonl", #""kind":"file","name":"12-30.jpg""#, #""kind":"folder","name":"12-30.jpg""#,
         "Trip  1/Day: 1/12:30.jpg isn't there anymore with its new name"),
        ("listing-after.jsonl", #""inode":103"#, #""inode":903"#, "Trip  1/Day: 1/12:30.jpg isn't the file that has its new name"),
        ("listing-after.jsonl", #""name":"stays.jpg""#, #""name":"went.jpg""#, "Trip  1/Day: 1/deep/stays.jpg isn't there anymore"),
        ("listing-after.jsonl", #"{"hash":"#, #"{"inode":103,"kind":"file","name":"12:30.jpg","size":1,"time":1},{"hash":"#,
         "Trip  1/Day: 1/12:30.jpg still has its old name too"),
        // The files don't belong together, or aren't complete.
        ("listing-after.jsonl", #"{"end":"#, #"{"end":1"#, "listing-after.jsonl isn't complete"),
        ("listing-after.jsonl", "/nas/library", "/nas/other", "the files are about different folders on the NAS"),
        ("renames.log", #"{"state":"all renamed"}"#, "", "the log isn't complete"),
        ("renames.jsonl", #"{"end":3}"#, #"{"end":3 }"#, "the log is about another list"),
        ("renames.log", "12-30.jpg", "12-31.jpg", "12:30.jpg was renamed in another way than planned"),
        ("renames.log", "12-30.jpg", ".12.jpg", "Trip  1/Day: 1/12:30.jpg was renamed to .12.jpg, which chidori never shows"),
        ("renames.log", "12-30.jpg", "con.jpg", "Trip  1/Day: 1/12:30.jpg was renamed to con.jpg, but the share would show a made-up name for that"),
        ("renames.log", "12:30.jpg", "12:31.jpg", "Trip  1/Day: 1/12:31.jpg was renamed, but wasn't in the first list"),
    ]) func theCheckFindsWhatIsWrongOnTheNAS(file: String, old: String, new: String, problem: String) throws {
        let world = try makeWorld()
        try world.run.apply()
        let text = try world.run.text(file)
        #expect(text.contains(old))
        try Data(text.replacing(old, with: new).utf8).write(to: world.run.file(file))
        let found = try problems(world)
        #expect(found.contains(problem), "\(found)")
    }

    @Test func aFileThatSomebodyChangedOrAddedIsOnlyNoted() throws {
        let world = try makeWorld()
        try world.run.apply()
        let text = try world.run.text("listing-after.jsonl")
        let changed = text.replacing(#""name":"12-30.jpg","size":1000"#, with: #""name":"12-30.jpg","size":1001"#)
            .replacing(#"{"inode":105,"#, with: #"{"inode":999,"kind":"file","name":"new.jpg","size":1,"time":1},{"inode":105,"#)
            .replacing(#"{"hash":"#, with: #"{"inode":998,"kind":"file","name":"12:30.jpg","size":1,"time":1},{"hash":"#)
        try Data(changed.utf8).write(to: world.run.file("listing-after.jsonl"))
        let answer = try world.run.check()
        #expect(answer.passed)
        #expect(Set(answer.checks.flatMap(\.notes)) == [
            "Trip  1/Day: 1/12:30.jpg was changed by somebody meanwhile", "new.jpg is new there",
            // Another file than the one that had this name.
            "Trip  1/Day: 1/12:30.jpg is new there",
        ])
    }

    /// chidori looks for the file by exactly this name.
    @Test func theCheckFindsAnotherCharacterThanTheShareShows() throws {
        let nas = try MadeUpNAS()
        try nas.folder(RealName("Dogs | Cats  1"), shown: "Dogs \u{F027} Cats  1")
        try nas.want("Dogs | Cats  1", "Dogs | Cats 1", isFolder: true)
        let run = try nas.prepare()
        try run.renameOnTheNAS()
        try run.apply()
        #expect(try run.check().passed)
        let found = try problems(World(nas: nas, run: run, photo: 0, inside: 0), """
            UPDATE folders SET display_name = 'Dogs \u{F022} Cats 1', display_path = 'library/Dogs \u{F022} Cats 1',
                canonical_key = 'library/dogs \u{F022} cats 1' WHERE id = 2
            """)
        #expect(found == ["Dogs \u{F027} Cats  1 is called Dogs \u{F022} Cats 1 now, but Dogs \u{F027} Cats 1 on the NAS"])
    }

    /// It finds out itself what is sure, and doesn't believe the first program.
    @Test func theCheckDoesntBelieveAnUnsureName() throws {
        let world = try makeWorld()
        try world.run.apply()
        // As if the first program had missed that chidori knows two that fit.
        let found = try problems(world, """
            INSERT INTO media_items (folder_id, kind, display_name, canonical_name, file_size, modified_at, date_added)
            SELECT folder_id, kind, 'B~1.JPG', 'b~1.jpg', file_size, modified_at, 1 FROM media_items WHERE id = \(world.photo)
            """, in: ["before.sqlite", "after.sqlite"])
        #expect(found.contains("Trip  1/Day: 1/12:30.jpg was renamed, but nobody can say for sure what chidori calls it"), "\(found)")
    }

    @Test func eachRefusalSaysWhatToDo() {
        let refusals: [any Error] = [
            NamesRefusal.programsOpen(["chidori"]), NamesRefusal.noRootFolder, NamesRefusal.folderOfTheTakeover, NamesRefusal.wrongFile("a"),
            NamesRefusal.incompleteFile("a"), NamesRefusal.nothingToRename, NamesRefusal.notARun, NamesRefusal.logUnfinished,
            NamesRefusal.logOfAnotherRun, NamesRefusal.nothingWasRenamed, NamesRefusal.catalogDiffers, SwapRefusal.notChecked,
            TakeoverRefusal.interruptedMove("place", run: "run-1"), NamesRefusal.notAWholePath("a"), NamesRefusal.checkDisagrees,
            SwapRefusal.checkFailed, SwapRefusal.catalogChanged, SwapRefusal.oldBackup("chidori-1", hours: 30), SwapRefusal.noBackup(folder: "/x"),
        ]
        for refusal in refusals {
            let text = explanationOfNames(refusal)
            #expect(!text.contains("take-over") && !text.contains("mistake") && text.hasSuffix(".") || text.contains("just clean-names"), "\(text)")
        }
    }
    /// The takeover's advice is to open chidori for a new backup, and to make a new run. That would be a trap once the NAS
    /// has the new names: the catalog isn't the one of the run anymore, and a new run knows nothing of them.
    @Test func noAdviceLeadsBackToChidoriOnceTheNASHasTheNewNames() {
        for refusal in [
            SwapRefusal.checkFailed, .catalogChanged, .oldBackup("chidori-1", hours: 30), .noBackup(folder: "/x"),
        ] {
            let text = explanationOfNames(refusal)
            #expect(!text.contains("new run") && !text.contains(". Open chidori") && !text.contains(", open chidori"), "\(text)")
        }
        #expect(explanationOfNames(SwapRefusal.oldBackup("chidori-1", hours: 30)).contains("--without-backup"))
    }
}
