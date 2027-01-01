// Covers "The log is damaged" and "An entry of a newer version" in features/app/event-log.feature.
import Foundation
import GRDB
import Synchronization
import Testing
import ChidoriServices
import TestSupport
@testable import ChidoriPersistence

private let event = StoredEvent(
    startedAt: 1, endedAt: 1, lastAt: 1, run: 1, kind: "changes.labels", contents: "{}")

/// A class, because a `Mutex` itself can't be handed around.
private final class Openings: Sendable {
    private let values = Mutex<[Bool]>([])
    var all: [Bool] { values.withLock { $0 } }
    func add(_ replacing: Bool) { values.withLock { $0.append(replacing) } }
}

@Suite struct EventLogDatabaseTests {
    private func withFolder(_ body: (URL, URL) async throws -> Void) async throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("chidori-event-log-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try await body(folder, folder.appendingPathComponent("event-log.sqlite"))
    }

    private func damage(_ url: URL) throws {
        let size = try Data(contentsOf: url).count
        let file = try FileHandle(forWritingTo: url)
        try file.write(contentsOf: Data(repeating: 0x5A, count: size))
        try file.close()
    }

    /// The log as in the app, and whether each opening was to replace the file.
    private func openLog(in folder: URL) -> (log: EventLog, openings: Openings) {
        let openings = Openings()
        let log = EventLog(clock: FakeClock(), failed: { _ in }) { replacing in
            openings.add(replacing)
            return try EventLogDatabase(directory: folder, replacing: replacing)
        }
        return (log, openings)
    }

    private func rows(_ store: EventLogDatabase) async throws -> [EventLogRow] {
        try await store.rows(matching: EventQuery(), before: nil, limit: 100)
    }

    @Test func theLogIsKeptUntilTheNextStart() async throws {
        try await withFolder { folder, _ in
            // The folder of a first start isn't there yet.
            let folder = folder.appendingPathComponent("Chidori")
            let first = try EventLogDatabase(directory: folder, replacing: false)
            _ = try await first.save([EventToSave(event)])
            await first.close()
            await #expect(throws: EventLogStoreError.self) { try await first.save([EventToSave(event)]) }
            #expect(try await rows(EventLogDatabase(directory: folder, replacing: false)).map(\.event) == [event])
        }
    }

    /// Or a failure that was counted in an earlier entry could stay there as well, or be lost.
    @Test func entriesAreOnlyRemovedIfTheNewOnesAreSaved() async throws {
        try await withFolder { folder, _ in
            let store = try EventLogDatabase(directory: folder, replacing: false)
            let ids = try await store.save([EventToSave(event)])
            var impossible = event
            impossible.count = 0

            await #expect(throws: EventLogStoreError.self) {
                _ = try await store.save([EventToSave(impossible)], removing: ids)
            }

            #expect(try await rows(store).map(\.id) == ids)
        }
    }

    @Test(arguments: ["damaged", "no database"])
    func aDamagedFileIsReplacedAndNothingElseIsTouched(what: String) async throws {
        try await withFolder { folder, url in
            let store = try EventLogDatabase(directory: folder, replacing: false)
            _ = try await store.save((1...500).map { _ in EventToSave(event) })
            await store.close()
            let catalog = folder.appendingPathComponent("catalog.sqlite")
            try Data("labels".utf8).write(to: catalog)
            if what == "damaged" {
                try damage(url)
            } else {
                try Data("no database at all, but longer than its header would be. ".utf8).write(to: url)
            }
            let before = try Data(contentsOf: url)
            await #expect(throws: EventLogStoreError.damaged) {
                let store = try EventLogDatabase(directory: folder, replacing: false)
                _ = try await store.save([EventToSave(event)])
            }
            if what == "no database" { #expect(try Data(contentsOf: url) == before, "nobody asked to replace it") }

            let new = try EventLogDatabase(directory: folder, replacing: true)
            #expect(try await new.save([EventToSave(event)]) == [1])
            #expect(try await rows(new).count == 1)
            #expect(try Data(contentsOf: catalog) == Data("labels".utf8))
            await new.close()
        }
    }

    /// With the actor, as in the app: also while the file is open.
    @Test func aFileThatIsDamagedWhileItIsOpenIsReplaced() async throws {
        try await withFolder { folder, url in
            let (log, openings) = openLog(in: folder)
            log.record(.quit)
            await log.waitUntilSaved()
            for suffix in ["", "-wal"] { try damage(URL(fileURLWithPath: url.path + suffix)) }
            // SQLite can still have the pages in memory. Then only reading finds the damage.
            log.record(.quit)
            await log.waitUntilSaved()
            _ = try await log.entries(limit: 10)
            log.record(.quit)
            await log.waitUntilSaved()
            let events = try await log.entries(limit: 10).map(\.event)
            #expect(events.first == .quit)
            #expect(events.last == .entriesMissing(MissingEntries(count: nil)))
            #expect(openings.all == [false, true])
        }
    }

    /// That isn't damage: another file can be in its place by now, and that one isn't to be deleted.
    @Test func aFileThatIsDeletedWhileItIsOpenBeginsAgainWithTheNextStart() async throws {
        try await withFolder { folder, url in
            let (log, openings) = openLog(in: folder)
            log.record(.quit)
            await log.waitUntilSaved()
            for suffix in ["", "-wal", "-shm"] { try FileManager.default.removeItem(atPath: url.path + suffix) }
            for _ in 1...2 {
                log.record(.quit)
                await log.waitUntilSaved()
                _ = try? await log.entries(limit: 10)
            }
            #expect(openings.all == [false])
            let (next, _) = openLog(in: folder)
            next.record(.quit)
            await next.waitUntilSaved()
            #expect(try await next.entries(limit: 10).map(\.event) == [.quit])
        }
    }

    /// A newer version can have states and levels that this one doesn't know.
    @Test func anUnknownStateOrLevelIsKeptWithAllOtherEntries() async throws {
        try await withFolder { folder, url in
            let store = try EventLogDatabase(directory: folder, replacing: false)
            _ = try await store.save((1...100).map { _ in EventToSave(event) })
            await store.close()
            let newer = try DatabaseQueue(path: url.path)
            try await newer.write { db in
                try db.execute(sql: """
                    INSERT INTO events (started_at, ended_at, last_at, state, kind, severity, count, run, contents)
                    VALUES (1, NULL, 1, 'paused', 'changes.labels', 0, 1, 1, '{}'),
                        (1, 1, 1, 'done', 'changes.labels', 3, 1, 1, '{}')
                    """)
            }
            try newer.close()

            let (log, openings) = openLog(in: folder)
            log.record(.quit)
            await log.waitUntilSaved()
            let entries = try await log.entries(limit: 200)
            #expect(entries.count == 103)
            #expect(entries.prefix(4).map(\.state.rawValue) == ["done", "done", "paused", "done"])
            #expect(entries.prefix(4).map(\.severity.rawValue) == [0, 3, 0, 0])
            #expect(entries.first?.event == .quit)
            #expect(openings.all == [false])
        }
    }

    /// Another version could still read it.
    @Test func aFileWithAnotherTableIsLeftAlone() async throws {
        try await withFolder { folder, url in
            let other = try DatabaseQueue(path: url.path)
            try await other.write { try $0.execute(sql: "CREATE TABLE events (id INTEGER); INSERT INTO events VALUES (7)") }
            try other.close()
            let (log, openings) = openLog(in: folder)
            log.record(.quit)
            await log.waitUntilSaved()
            await #expect(throws: EventLogStoreError.failed(code: "SQLite 1")) { try await log.entries(limit: 10) }
            #expect(openings.all == [false])
            let ids = try await DatabaseQueue(path: url.path).read { try Int.fetchAll($0, sql: "SELECT id FROM events") }
            #expect(ids == [7])
        }
    }

    /// It isn't chidori's to delete.
    @Test func aFolderInItsPlaceIsLeftAlone() async throws {
        try await withFolder { folder, url in
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
            for replacing in [false, true] {
                do {
                    _ = try EventLogDatabase(directory: folder, replacing: replacing)
                    Issue.record("opened a folder")
                } catch EventLogStoreError.failed(let code) {
                    #expect(!code.contains(folder.lastPathComponent), "it goes to the log of macOS")
                }
            }
            #expect(FileManager.default.fileExists(atPath: url.path))
        }
    }
}
