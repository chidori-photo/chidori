import Foundation
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

/// Counts in the real catalog. A count can fail or wait for a gate, and then it has read the
/// catalog already, so it doesn't know later changes.
final class PhotoCountProbe: PhotoCountCatalog, @unchecked Sendable {
    private let base: any PhotoCountCatalog
    private let lock = NSLock()
    private var gate: AppTestGate?
    private var fails = false
    private var started = 0
    private var read = 0
    private var onMainThread = false

    init(_ base: any PhotoCountCatalog) { self.base = base }

    var startedCount: Int { lock.withLock { started } }
    /// How many counts have read their numbers. What changes from then on isn't in them.
    var readCount: Int { lock.withLock { read } }
    var wasOnMainThread: Bool { lock.withLock { onMainThread } }

    func holdNextCount(with gate: AppTestGate) { lock.withLock { self.gate = gate } }
    func setFails(_ fails: Bool) { lock.withLock { self.fails = fails } }

    private func start(isMainThread: Bool) -> (AppTestGate?, Bool) {
        lock.withLock {
            defer { gate = nil }
            started += 1
            onMainThread = onMainThread || isMainThread
            return (gate, fails)
        }
    }

    func photoCounts() async throws -> [PhotoCount] {
        try await count(isMainThread: pthread_main_np() != 0) { try await base.photoCounts() }
    }

    func photoCountsOfKeywords() async throws -> [Int64: Int] {
        try await count(isMainThread: pthread_main_np() != 0) { try await base.photoCountsOfKeywords() }
    }

    private func count<Counts>(isMainThread: Bool, _ read: () async throws -> Counts) async throws -> Counts {
        let (gate, fails) = start(isMainThread: isMainThread)
        let counts = try await read()
        lock.withLock { self.read += 1 }
        await gate?.wait()
        if fails {
            throw CatalogError.storageFailure
        }
        return counts
    }
}

/// The pause after each count. It ends at once unless it waits for a gate.
final class PhotoCountPauses: @unchecked Sendable {
    private let lock = NSLock()
    private var gate: AppTestGate?
    private var started = 0

    var startedCount: Int { lock.withLock { started } }

    func holdNext(with gate: AppTestGate) { lock.withLock { self.gate = gate } }

    func pause() async {
        let gate = lock.withLock {
            defer { gate = nil }
            started += 1
            return gate
        }
        await gate?.wait()
    }
}

/// A library with the folders Photos (3 photos), Other (1) and Empty.
@MainActor
struct CountedLibrary {
    nonisolated static let root = "/Volumes/Test/Library"

    nonisolated static func file(_ name: String, size: Int64 = 100) -> FileEntry {
        FileEntry(name: name, kind: .regularFile, fileSize: size, modifiedAt: 1_000)
    }

    private nonisolated static func folder(_ name: String) -> FileEntry {
        FileEntry(name: name, kind: .directory, fileSize: nil, modifiedAt: 1_000)
    }

    let directory: URL
    let fileSystem = FakeFileSystem([
        Self.root: [Self.folder("Photos"), Self.folder("Other"), Self.folder("Empty")],
        Self.root + "/Photos": [Self.file("a.jpg"), Self.file("b.jpg", size: 200), Self.file("c.jpg", size: 300)],
        Self.root + "/Other": [Self.file("o.jpg", size: 400)],
    ])
    let decoder = HoldableDecoder()
    let environment: AppEnvironment
    /// Counts for the folder tree.
    let probe: PhotoCountProbe
    /// Counts for the Keyword List.
    let keywordProbe: PhotoCountProbe
    let pauses = PhotoCountPauses()
    let model: AppModel

    init(isIndexed: Bool = true) async throws {
        directory = try makeTemporaryDirectory()
        var environment = try makeTestEnvironment(
            databaseURL: directory.appendingPathComponent("Chidori/catalog.sqlite"),
            fileSystem: fileSystem, decoder: decoder)
        try addLibraryRoot(to: environment)
        if isIndexed {
            _ = try environment.chooseIndexScope.execute(.everything)
            _ = try await environment.indexer.runNextJob()
        }
        let probe = PhotoCountProbe(try #require(environment.catalogStore as? any PhotoCountCatalog))
        environment.countPhotosInFolders = CountPhotosInFolders(catalog: probe)
        self.probe = probe
        keywordProbe = PhotoCountProbe(try #require(environment.catalogStore as? any PhotoCountCatalog))
        environment.countPhotosOfKeywords = CountPhotosOfKeywords(catalog: keywordProbe)
        self.environment = environment
        model = AppModel(
            openEnvironment: { [environment] in environment }, pollInterval: .milliseconds(5),
            folderListInterval: .milliseconds(20), scheduledRescansEnabled: false,
            pauseBetweenPhotoCounts: { [pauses] in await pauses.pause() })
    }

    /// The numbers by the names of the folders.
    var numbers: [String: Int] {
        Dictionary(uniqueKeysWithValues: model.folderRows.compactMap { row in
            model.photoCounts[row.folder.id].map { (row.folder.displayName, $0) }
        })
    }

    /// Opens the library, which begins the first count.
    func start() async throws {
        await model.start()
        try #require(model.folderCounting.task != nil || probe.startedCount > 0)
    }

    /// Waits until everything is counted.
    func finishCounting() async {
        await waitUntil { model.folderCounting.task == nil && model.keywordCounting.task == nil }
    }

    /// Opens the library and the panel with the Keyword List, which begins to count its numbers.
    func startWithKeywordList() async throws {
        await model.start()
        await finishCounting()
        await model.selectFolder(try id("Photos"))
        await finishCounting()
        model.expandsKeywordList = true
        try showPanel()
    }

    func showPanel() throws {
        let count = keywordProbe.startedCount
        model.showsRightPanel = true
        try #require(model.keywordCounting.task != nil || keywordProbe.startedCount > count, "it counts")
    }

    /// The numbers by the paths of the keywords.
    func keywordNumbers() throws -> [String: Int] {
        let tree = try environment.photoKeywords.all()
        return Dictionary(uniqueKeysWithValues: tree.keywords.compactMap { keyword in
            model.keywordList.photoCounts[keyword.id].map { count in
                (tree.path(of: keyword.id).map(\.name.text).joined(separator: " > "), count)
            }
        })
    }

    func id(_ name: String) throws -> Int64 {
        try #require(model.folderRows.first { $0.folder.displayName == name }).folder.id
    }

    func remove() {
        decoder.release()
        try? FileManager.default.removeItem(at: directory)
    }
}
