// Covers no feature file: the clean names for files on the NAS aren't part of the app (#970).
import Foundation
import GRDB
import Testing
@testable import CleanNames

@Suite struct PythonProgramTests {
    /// Their own tests are in Python, too. So those for the NAS can also run on Linux.
    @Test(arguments: ["test_clean_names.py", "test_check.py"]) func itsOwnTestsPass(tests: String) throws {
        let (status, text) = try runPython(tests)
        #expect(status == 0, "\(text)")
        #expect(text.contains(/Ran [0-9]{2,} tests/))
    }

    /// Everything as in the README, with the real programs and a small library on this Mac.
    @Test func allStepsFitTogether() throws {
        let nas = try MadeUpNAS(), files = FileManager.default
        let library = nas.base.appending(path: "library", directoryHint: .isDirectory)
        func write(_ path: String, _ text: String, second: Double) throws {
            let file = library.appending(path: path)
            try files.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: file)
            try files.setAttributes([.modificationDate: Date(timeIntervalSince1970: second)], ofItemAtPath: file.path)
        }
        try write("Trip  1/12:30 .jpg", "one", second: 5)
        try write("Trip  1/stays.jpg", "stays", second: 6)
        try write("Trip  1/twin: 1.jpg", "123", second: 7)
        try write("Trip  1/twin: 2.jpg", "456", second: 7)
        let trip = try #require(try nas.folder(RealName("Trip  1"), shown: "Trip  1"))
        let first = try nas.item("A1B2C~1.JPG", in: trip, size: 3, milliseconds: 5_000, label: .red)
        let stays = try nas.item("stays.jpg", in: trip, size: 5, milliseconds: 6_000)
        // SHA-256 of "123" and "456".
        let hashes = ["a665a45920422f9d417e4867efdc4fb8a04a1f3fff1fa07e998e86f7f7a27ae3", "b3a8e0e1f9ab1bfe3a36f231f676f78bb30a519d2b21e6c530c0eee8ebb4a5d0"]
        let twins = [
            try nas.item("X1~1.JPG", in: trip, size: 3, milliseconds: 7_000), try nas.item("X2~1.JPG", in: trip, size: 3, milliseconds: 7_000),
        ]
        try nas.change { db in
            for (twin, hash) in zip(twins, hashes.reversed()) {
                try db.execute(sql: "UPDATE media_items SET quick_hash = unhex(?) WHERE id = ?", arguments: [hash, twin])
            }
        }
        let plan = nas.base.appending(path: "plan.json"), folder = library.path + "/Trip  1"
        let wanted: [[Any]] = [
            [1, library.path, "Trip  1", "Trip 1", ["spaces"]], [0, folder, ["hex": "31323a3330202e6a7067"], "12-30.jpg", ["colon"]],
            [0, folder, "twin: 1.jpg", "twin 1.jpg", ["colon"]], [0, folder, "twin: 2.jpg", "twin 2.jpg", ["colon"]],
        ]
        try JSONSerialization.data(withJSONObject: wanted).write(to: plan)
        func python(_ arguments: String...) throws {
            let (status, text) = switch arguments.count {
            case 2: try runPython("clean_names.py", arguments[0], arguments[1])
            case 3: try runPython("clean_names.py", arguments[0], arguments[1], arguments[2])
            default: try runPython("clean_names.py", arguments[0], arguments[1], arguments[2], arguments[3])
            }
            #expect(status == 0, "\(text)")
        }
        func names() throws -> Set<String> { try Set(files.subpathsOfDirectory(atPath: library.path)) }
        let before = try names()

        try python("list", plan.path, library.path, nas.listing.path)
        let prepared = try NamesRun.prepare(catalog: nas.catalog, listing: nas.listing, folder: nas.runs, openPrograms: { [] })
        #expect(prepared.renames == 4 && prepared.kept == 0)
        let renames = prepared.folder.appending(path: "renames.jsonl").path, log = nas.base.appending(path: "names.log").path
        try python("rename", renames, log)
        #expect(try names() == before)
        try python("rename", renames, log, "--really")
        #expect(try names() == ["Trip 1", "Trip 1/12-30.jpg", "Trip 1/stays.jpg", "Trip 1/twin 1.jpg", "Trip 1/twin 2.jpg"])
        let after = nas.base.appending(path: "after.jsonl")
        try python("look", log, nas.listing.path, after.path)
        _ = try NamesRun.apply(run: prepared.folder, log: URL(filePath: log), listingAfter: after)
        let answer = try CheckAnswer(checking: prepared.folder)
        #expect(answer.passed, "\(answer.text)")
        #expect(try MadeUpNAS.paths(prepared.folder.appending(path: "after.sqlite")) == [
            first: "library/Trip 1/12-30.jpg", stays: "library/Trip 1/stays.jpg", twins[0]: "library/Trip 1/twin 2.jpg",
            twins[1]: "library/Trip 1/twin 1.jpg",
        ])
        try python("undo", log, "--really")
        #expect(try names() == before)
    }
}
