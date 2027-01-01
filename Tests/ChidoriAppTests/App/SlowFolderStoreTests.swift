// Covers "Slow folders are tried once more" in features/indexing/slow-folders.feature: what
// chidori remembers of them.
import Foundation
import Testing
import ChidoriDomain
import ChidoriServices
import TestSupport
@testable import ChidoriApp

/// Settings in a file of their own, so that the test stays out of the real ones.
private func makeDefaults(in directory: URL) throws -> UserDefaults {
    try #require(UserDefaults(suiteName: directory.appendingPathComponent("settings").path))
}

/// What the indexer needs from every store.
@Test(arguments: [true, false])
func slowFoldersAreRememberedAndForgotten(inSettings: Bool) throws {
    let directory = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let store: any SlowFolderStore = inSettings
        ? UserDefaultsSlowFolderStore(defaults: try makeDefaults(in: directory)) : EphemeralSlowFolderStore()
    #expect(store.load() == nil)
    let first = SlowFolders(jobID: 3, folderIDs: [7, Int64.max])
    store.save(first)
    #expect(store.load() == first)
    let next = SlowFolders(jobID: 4, folderIDs: [])
    store.save(next)
    #expect(store.load() == next)
    store.save(nil)
    #expect(store.load() == nil)
}

@Test(arguments: [
    #""text""#, #"{"job": 3}"#, #"{"job": "3", "folders": [7]}"#, #"{"job": 3, "folders": ["7"]}"#,
])
func damagedSettingsHaveNoSlowFolders(json: String) throws {
    let directory = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let defaults = try makeDefaults(in: directory)
    let stored = try JSONSerialization.jsonObject(with: Data(json.utf8), options: .fragmentsAllowed)
    defaults.set(stored, forKey: UserDefaultsSlowFolderStore.key)
    #expect(UserDefaultsSlowFolderStore(defaults: defaults).load() == nil)
}

/// "S" is slow, and chidori quits while it reads "T". Opened again, it leaves "S" for the end.
@Test func aSlowFolderIsRememberedAfterQuitting() async throws {
    let directory = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let root = "/Volumes/Test/Library"
    let nas = FakeFileSystem([
        root: ["S", "T"].map { FileEntry(name: $0, kind: .directory) }, root + "/S": [], root + "/T": [],
    ])
    nas.setFailure(.timedOut, at: root + "/S")
    nas.setFailure(.unavailable, at: root + "/T")
    let listed = ListedFolders()
    nas.setBeforeListing { listed.add($0) }
    let defaults = try makeDefaults(in: directory)

    func open() throws -> AppEnvironment {
        try makeTestEnvironment(
            databaseURL: directory.appendingPathComponent("catalog.sqlite"), fileSystem: nas,
            slowFolderStore: UserDefaultsSlowFolderStore(defaults: defaults))
    }

    let first = try open()
    try addLibraryRoot(to: first)
    _ = try first.chooseIndexScope.execute(.everything)
    await #expect(throws: IndexingError.self) { try await first.indexer.runNextJob() }
    #expect(listed.takeNames() == ["Library", "S", "T"])

    nas.setFailure(nil, at: root + "/S")
    nas.setFailure(nil, at: root + "/T")
    let second = try open()
    #expect(try second.catalogStore.failedFolders().isEmpty)
    _ = try #require(try await second.indexer.runNextJob())
    #expect(listed.takeNames() == ["T", "S"])
    #expect(try second.catalogStore.folders().allSatisfy { $0.indexState == .indexed })
}

private final class ListedFolders: @unchecked Sendable {
    private let lock = NSLock()
    private var names: [String] = []

    func add(_ path: String) {
        lock.withLock { names.append(String(path.split(separator: "/").last ?? "")) }
    }

    func takeNames() -> [String] {
        lock.withLock {
            defer { names = [] }
            return names
        }
    }
}
