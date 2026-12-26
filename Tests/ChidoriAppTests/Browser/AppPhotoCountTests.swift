// Scenarios: "The numbers are there when the library is", "The numbers follow what changes",
// "The numbers grow while indexing runs", "Many changes don't keep chidori counting", "Only the
// newest count stays" and "Counting never holds me up" in features/browsing/photo-counts.feature.
import Foundation
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

/// Counts in the real catalog. A count can fail or wait for a gate, and then it has read the
/// catalog already, so it doesn't know later changes.
private final class PhotoCountProbe: PhotoCountCatalog, @unchecked Sendable {
    private let base: any PhotoCountCatalog
    private let lock = NSLock()
    private var gate: AppTestGate?
    private var fails = false
    private var started = 0
    private var onMainThread = false

    init(_ base: any PhotoCountCatalog) { self.base = base }

    var startedCount: Int { lock.withLock { started } }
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
        let (gate, fails) = start(isMainThread: pthread_main_np() != 0)
        let counts = try await base.photoCounts()
        await gate?.wait()
        if fails {
            throw CatalogError.storageFailure
        }
        return counts
    }
}

/// The pause after each count. It ends at once unless it waits for a gate.
private final class PhotoCountPauses: @unchecked Sendable {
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

private func file(_ name: String, size: Int64 = 100) -> FileEntry {
    FileEntry(name: name, kind: .regularFile, fileSize: size, modifiedAt: 1_000)
}

private func folder(_ name: String) -> FileEntry {
    FileEntry(name: name, kind: .directory, fileSize: nil, modifiedAt: 1_000)
}

private let root = "/Volumes/Test/Library"

/// A library with the folders Photos (3 photos), Other (1) and Empty.
@MainActor
private struct CountedLibrary {
    let directory: URL
    let fileSystem = FakeFileSystem([
        root: [folder("Photos"), folder("Other"), folder("Empty")],
        root + "/Photos": [file("a.jpg"), file("b.jpg", size: 200), file("c.jpg", size: 300)],
        root + "/Other": [file("o.jpg", size: 400)],
    ])
    let decoder = HoldableDecoder()
    let environment: AppEnvironment
    let probe: PhotoCountProbe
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
        try #require(model.photoCountTask != nil || probe.startedCount > 0)
    }

    /// Waits until everything is counted.
    func finishCounting() async {
        while let count = model.photoCountTask { await count.value }
    }

    func id(_ name: String) throws -> Int64 {
        try #require(model.folderRows.first { $0.folder.displayName == name }).folder.id
    }

    func remove() {
        decoder.release()
        try? FileManager.default.removeItem(at: directory)
    }
}

private let allNumbers = ["Library": 4, "Photos": 3, "Other": 1, "Empty": 0]

@MainActor
@Test func theNumbersComeOnceTheLibraryIsThere() async throws {
    let library = try await CountedLibrary()
    defer { library.remove() }
    let gate = AppTestGate()
    library.probe.holdNextCount(with: gate)

    try await library.start()
    #expect(library.model.folderRows.count == 4)
    #expect(library.numbers.isEmpty)
    await waitUntil { library.probe.startedCount == 1 }
    // Neither opening a folder nor a change waits for the count.
    await library.model.selectFolder(try library.id("Photos"))
    #expect(library.model.folderContents?.items.count == 3)
    await library.model.setFolderLabel(.red, for: [try library.id("Other")])
    #expect(library.model.folderList.known([try library.id("Other")]).first?.colorLabel == .red)
    #expect(library.numbers.isEmpty)

    gate.open()
    await library.finishCounting()
    #expect(library.numbers == allNumbers)
    #expect(!library.probe.wasOnMainThread)
}

@MainActor
@Test func nothingIsShownThatIsNotKnown() async throws {
    let library = try await CountedLibrary(isIndexed: false)
    defer { library.remove() }
    try await library.start()
    await library.finishCounting()
    #expect(library.model.photoCounts.isEmpty)

    await library.model.indexEverything()
    await library.finishCounting()
    #expect(library.numbers == allNumbers)

    // After an error, the numbers may be wrong.
    library.probe.setFails(true)
    await library.model.refreshLibrary()
    await library.finishCounting()
    #expect(library.model.photoCounts.isEmpty)
}

@MainActor
@Test func theNumbersFollowAMovedPhoto() async throws {
    let library = try await CountedLibrary()
    defer { library.remove() }
    try await library.start()
    await library.finishCounting()
    #expect(library.numbers == allNumbers)

    library.fileSystem.setListing([file("a.jpg"), file("b.jpg", size: 200)], at: root + "/Photos")
    library.fileSystem.setListing([file("o.jpg", size: 400), file("c.jpg", size: 300)], at: root + "/Other")
    await library.model.rescanIndexedFolders()
    await library.finishCounting()
    #expect(library.numbers == ["Library": 4, "Photos": 2, "Other": 2, "Empty": 0])
}

@MainActor
@Test func theNumbersFollowWhatOpeningAFolderFinds() async throws {
    let library = try await CountedLibrary()
    defer { library.remove() }
    try await library.start()
    await library.finishCounting()
    #expect(library.numbers == allNumbers)

    library.fileSystem.setListing([file("a.jpg"), file("b.jpg", size: 200)], at: root + "/Photos")
    await library.model.selectFolder(try library.id("Photos"))
    await library.finishCounting()
    #expect(library.numbers == ["Library": 3, "Photos": 2, "Other": 1, "Empty": 0])

    // Another folder is open by the time a new photo is found.
    library.fileSystem.setListing([file("o.jpg", size: 400), file("new.jpg", size: 500)], at: root + "/Other")
    library.decoder.hold()
    let other = try library.id("Other")
    let opening = Task { await library.model.selectFolder(other) }
    await waitUntil { library.model.isRescanning }
    library.model.selectedFolderID = try library.id("Empty")
    library.decoder.release()
    await opening.value
    await library.finishCounting()
    #expect(library.numbers == ["Library": 4, "Photos": 2, "Other": 2, "Empty": 0])
}

@MainActor
@Test func aCountThatRunsIsFinishedAndThenAnotherOneFollows() async throws {
    let library = try await CountedLibrary()
    defer { library.remove() }
    let (count, pause) = (AppTestGate(), AppTestGate())
    defer { count.open(); pause.open() }
    library.probe.holdNextCount(with: count)
    library.pauses.holdNext(with: pause)
    try await library.start()
    await waitUntil { library.probe.startedCount == 1 }

    library.fileSystem.setListing([file("a.jpg")], at: root + "/Photos")
    await library.model.selectFolder(try library.id("Photos"))
    #expect(library.numbers.isEmpty)
    count.open()
    await waitUntil { library.pauses.startedCount == 1 }
    #expect(library.numbers == allNumbers, "a series of changes doesn't keep numbers away")
    #expect(library.probe.startedCount == 1)

    pause.open()
    await library.finishCounting()
    #expect(library.numbers == ["Library": 2, "Photos": 1, "Other": 1, "Empty": 0])
    #expect(library.probe.startedCount == 2)
}

/// Without indexing, because there is no other limit then.
@MainActor
@Test func manyChangesAreCountedOnceMoreAfterThePause() async throws {
    let library = try await CountedLibrary()
    defer { library.remove() }
    let pause = AppTestGate()
    defer { pause.open() }
    library.pauses.holdNext(with: pause)
    try await library.start()
    // The first count doesn't wait for a pause.
    await waitUntil { library.pauses.startedCount == 1 }
    #expect(library.numbers == allNumbers)

    for left in [["a.jpg", "b.jpg"], ["a.jpg"], []] {
        library.fileSystem.setListing(left.map { file($0) }, at: root + "/Photos")
        await library.model.rescanIndexedFolders()
        await library.model.refreshLibrary()
    }
    // Any of these counts would have begun by now.
    for _ in 0..<300 { await Task.yield() }
    #expect(library.probe.startedCount == 1)
    #expect(library.numbers == allNumbers)

    pause.open()
    await library.finishCounting()
    #expect(library.probe.startedCount == 2)
    #expect(library.numbers == ["Library": 1, "Photos": 0, "Other": 1, "Empty": 0])
}

/// Each poll asks for new numbers, 200 times a second here.
@MainActor
@Test func indexingDoesNotCountWithEveryPoll() async throws {
    let library = try await CountedLibrary(isIndexed: false)
    defer { library.remove() }
    let pause = AppTestGate()
    defer { pause.open() }
    library.pauses.holdNext(with: pause)
    try await library.start()
    await waitUntil { library.pauses.startedCount == 1 }

    library.decoder.hold()
    let job = Task { await library.model.indexEverything() }
    await waitUntil { library.model.indexProgress != nil }
    let polls = library.model.loadGeneration
    await waitUntil { library.model.loadGeneration >= polls + 20 }
    #expect(library.probe.startedCount == 1)

    library.decoder.release()
    await job.value
    #expect(library.probe.startedCount == 1, "also when it ends")
    pause.open()
    await library.finishCounting()
    #expect(library.numbers == allNumbers)
}

@MainActor
@Test func theNumbersGrowWhileIndexingRuns() async throws {
    let library = try await CountedLibrary(isIndexed: false)
    defer { library.remove() }
    let gate = AppTestGate()
    defer { gate.open() }
    library.fileSystem.setBeforeListing { path in
        if path.hasSuffix("/Photos") { gate.blockUntilOpen() }
    }
    try await library.start()
    let job = Task { await library.model.indexEverything() }
    await waitUntil { library.numbers == ["Library": 1, "Other": 1, "Empty": 0] }
    #expect(library.model.isIndexing)
    gate.open()
    await job.value
    await library.finishCounting()
    #expect(library.numbers == allNumbers)
}
