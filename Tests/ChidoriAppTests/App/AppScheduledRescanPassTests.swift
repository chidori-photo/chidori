// Covers what the window does with checks in features/app/scheduled-rescans.feature.
// `RunningChangeChecksTests` has the rules for running one.
import Foundation
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

private let mountPrefix = "/Volumes/Test/"

private func rescanEntry(_ name: String, size: Int64 = 100, modified: Int64 = 1_000) -> FileEntry {
    FileEntry(name: name, kind: .regularFile, fileSize: size, modifiedAt: modified)
}

private func rescanFingerprint() throws -> ContentFingerprint {
    try ContentFingerprint(fileSize: 100, sha256: String(repeating: "a", count: 64))
}

/// A fingerprint reader that can block chosen calls until the test releases them.
private final class BlockingAppHasher: ContentHasher, @unchecked Sendable {
    private let lock = NSLock()
    private let fingerprint: ContentFingerprint
    private let gates: [Int: AppTestGate]
    private var paths: [String] = []
    private var blockedCall: Int?

    init(fingerprint: ContentFingerprint, blocking calls: Set<Int>) {
        self.fingerprint = fingerprint
        gates = Dictionary(uniqueKeysWithValues: calls.map { ($0, AppTestGate()) })
    }

    var calledPaths: [String] {
        lock.withLock { paths }
    }

    func isBlocked(on call: Int) -> Bool {
        lock.withLock { blockedCall == call }
    }

    func open(call: Int) {
        gates[call]?.open()
    }

    func openAll() {
        gates.values.forEach { $0.open() }
    }

    func quickFingerprint(atPath path: String, size: Int64, modifiedAt: Int64) throws -> ContentFingerprint {
        let call = lock.withLock {
            paths.append(path)
            return paths.count
        }
        guard let gate = gates[call] else {
            return try fingerprint.forFile(size: size)
        }
        lock.withLock { blockedCall = call }
        gate.blockUntilOpen()
        lock.withLock {
            if blockedCall == call {
                blockedCall = nil
            }
        }
        return try fingerprint.forFile(size: size)
    }
}

/// Stands for the pause before a check that made way goes on. Each one lasts
/// until the test ends it.
private final class Pauses: @unchecked Sendable {
    private let lock = NSLock()
    private var started = 0
    private var ended = 0

    var startedCount: Int { lock.withLock { started } }

    /// Ends one more pause, also if it hasn't started yet.
    func endNext() {
        lock.withLock { ended += 1 }
    }

    func pause() async throws {
        let number = lock.withLock {
            started += 1
            return started
        }
        while lock.withLock({ ended }) < number {
            try await Task.sleep(for: .milliseconds(2))
        }
    }
}

@MainActor
private struct RescanLibrary {
    let directory: URL
    let environment: AppEnvironment
    let fileSystem: FakeFileSystem
    let model: AppModel
    let pauses = Pauses()
    let mountResolver = MutableMountResolver("/Volumes/Test")

    init(
        listing: [String: [FileEntry]],
        indexed: [String],
        hasher: any ContentHasher
    ) async throws {
        directory = try makeTemporaryDirectory()
        let fullListing = Dictionary(uniqueKeysWithValues: listing.map {
            (mountPrefix + $0.key, $0.value)
        })
        let fileSystem = FakeFileSystem(fullListing)
        self.fileSystem = fileSystem
        let openedEnvironment = try makeTestEnvironment(
            databaseURL: directory.appendingPathComponent("Chidori/catalog.sqlite"),
            fileSystem: fileSystem,
            mountResolver: mountResolver,
            hasher: hasher
        )
        environment = openedEnvironment
        try addLibraryRoot(to: openedEnvironment)
        if !indexed.isEmpty {
            let identity = try #require(VolumeIdentity(networkServer: "nas.local", share: "photos"))
            _ = try openedEnvironment.chooseIndexSubtrees.execute(try indexed.map {
                FolderLocation(volumeIdentity: identity, relativePath: try RelativePath($0))
            })
            _ = try await openedEnvironment.indexer.runNextJob()
        }
        model = AppModel(
            openEnvironment: { openedEnvironment },
            folderPicker: FakeFolderPicker(),
            pollInterval: .milliseconds(5),
            scheduledRescansEnabled: false,
            pauseBeforeContinuing: { [pauses] in try await pauses.pause() }
        )
        await model.start()
    }

    func folder(_ relative: String) throws -> Folder {
        try #require(try environment.catalogStore.folders().first {
            $0.path.displayPath == relative
        })
    }

    func addUnindexedFolder(_ relative: String) throws -> Folder {
        let writer = try #require(environment.catalogStore as? any CatalogWriter)
        let root = try #require(try environment.catalogStore.rootFolder())
        return try writer.upsertFolder(
            volumeID: root.volumeID,
            parentID: root.id,
            path: try RelativePath(relative),
            indexState: .notIndexed
        )
    }

    func setFiles(_ names: [String], in relative: String) {
        fileSystem.setListing(names.map { rescanEntry($0) }, at: absolute(relative))
    }

    func absolute(_ relative: String) -> String {
        mountPrefix + relative
    }

    /// When a check of all folders last finished or reached the hashing limit.
    var savedTime: Int64? {
        get throws {
            let root = try #require(try environment.catalogStore.rootFolder())
            return try environment.catalogStore.lastScheduledRescanAt(volumeID: root.volumeID)
        }
    }

    /// The names of the folders whose photos all have a fingerprint.
    func hashedFolders() throws -> [String] {
        try environment.catalogStore.folders().filter { folder in
            let items = try environment.catalogStore.mediaItems(inFolder: folder.id)
            return !items.isEmpty && items.allSatisfy { $0.contentFingerprint != nil }
        }.map(\.displayName).sorted()
    }

    func setChecked(_ folder: Folder, at time: Int64) throws {
        let writer = try #require(environment.catalogStore as? any CatalogWriter)
        _ = try writer.markFolderStale(folderID: folder.id)
        _ = try writer.markFolderIndexed(folderID: folder.id, checkedAt: time)
    }

    func remove() {
        try? FileManager.default.removeItem(at: directory)
    }
}

@MainActor
@Test(.timeLimit(.minutes(5)))
func openingFolderDuringScheduledRescanShowsChangesWithinOneFolder() async throws {
    let hasher = BlockingAppHasher(fingerprint: try rescanFingerprint(), blocking: [1, 3])
    let library = try await RescanLibrary(
        listing: [
            "Library/A": [rescanEntry("a.jpg")],
            "Library/B": [rescanEntry("b1.jpg")],
        ],
        indexed: ["Library/A", "Library/B"],
        hasher: hasher
    )
    defer {
        hasher.openAll()
        library.remove()
    }
    let folderA = try library.folder("Library/A")
    let folderB = try library.folder("Library/B")
    try library.setChecked(folderA, at: 100)
    try library.setChecked(folderB, at: 200)
    library.setFiles(["b1.jpg", "b2.jpg"], in: "Library/B")

    let rescan = Task { await library.model.rescanIndexedFolders() }
    await waitUntil { hasher.isBlocked(on: 1) }
    #expect(hasher.isBlocked(on: 1))
    let opening = Task { await library.model.selectFolder(folderB.id) }
    await waitUntil { library.model.folderContents?.folder.id == folderB.id }
    hasher.open(call: 1)
    await opening.value
    let names = library.model.folderContents?.items.map(\.displayName)
    hasher.openAll()
    rescan.cancel()
    _ = await rescan.value
    #expect(names == ["b1.jpg", "b2.jpg"])
}

@MainActor
@Test(.timeLimit(.minutes(5)))
func userStopsScheduledRescanFromTheStatusBar() async throws {
    let hasher = BlockingAppHasher(fingerprint: try rescanFingerprint(), blocking: [2])
    let library = try await RescanLibrary(
        listing: [
            "Library/A": [rescanEntry("a.jpg")],
            "Library/B": [rescanEntry("b1.jpg"), rescanEntry("b2.jpg")],
        ],
        indexed: ["Library/A", "Library/B"],
        hasher: hasher
    )
    defer {
        hasher.openAll()
        library.remove()
    }
    let folderA = try library.folder("Library/A")
    let folderB = try library.folder("Library/B")
    try library.setChecked(folderA, at: 100)
    try library.setChecked(folderB, at: 200)

    let rescan = Task { await library.model.rescanIndexedFolders() }
    await waitUntil { hasher.isBlocked(on: 2) }
    #expect(hasher.isBlocked(on: 2))
    let status = try #require(library.model.libraryStatus)
    #expect(status.controls.contains(.stopRescan))
    #expect(library.model.canPerform(.stopRescan))
    #expect(library.model.isWorking)
    #expect(library.model.libraryMenu.joined().contains { $0.control == .stopRescan })

    library.model.perform(.stopRescan)
    #expect(await rescan.value)
    #expect(try library.savedTime == nil)
    let stateA = try library.environment.catalogStore.folder(id: folderA.id)?.indexState
    let stateB = try library.environment.catalogStore.folder(id: folderB.id)?.indexState
    let itemsA = try library.environment.catalogStore.mediaItems(inFolder: folderA.id)
    hasher.openAll()

    #expect(!library.model.isCheckingFolders)
    #expect(!library.model.canPerform(.stopRescan))
    #expect(stateA == .indexed)
    #expect(stateB == .indexed)
    #expect(itemsA.allSatisfy { $0.contentFingerprint != nil })
}

// MARK: - A check that made way goes on by itself

/// Three indexed folders with one photo each. `A` was checked longest ago, and
/// contains the subfolder `Sub` if `hasSubfolder`.
@MainActor
private func makeThreeFolders(
    _ hasher: BlockingAppHasher,
    hasSubfolder: Bool = false
) async throws -> RescanLibrary {
    let subfolder = hasSubfolder ? [FileEntry(name: "Sub", kind: .directory)] : []
    let library = try await RescanLibrary(
        listing: [
            "Library/A": [rescanEntry("a.jpg")] + subfolder,
            "Library/B": [rescanEntry("b.jpg")],
            "Library/C": [rescanEntry("c.jpg")],
        ],
        indexed: ["Library/A", "Library/B", "Library/C"],
        hasher: hasher
    )
    for (index, name) in ["A", "B", "C"].enumerated() {
        try library.setChecked(library.folder("Library/" + name), at: Int64(100 * (index + 1)))
    }
    library.fileSystem.resetCalls()
    return library
}

@MainActor
@Test(.timeLimit(.minutes(5)))
func aCheckGoesOnAfterIOpenAFolder() async throws {
    let hasher = BlockingAppHasher(fingerprint: try rescanFingerprint(), blocking: [2])
    let library = try await makeThreeFolders(hasher)
    defer {
        hasher.openAll()
        library.remove()
    }
    let check = Task { await library.model.rescanIndexedFolders() }
    await waitUntil { hasher.isBlocked(on: 2) }

    await library.model.selectFolder(try library.folder("Library/C").id)
    #expect(library.fileSystem.listedPaths.last == library.absolute("Library/C"))
    await waitUntil { library.pauses.startedCount == 1 }
    #expect(try library.hashedFolders() == ["A"])
    #expect(try library.savedTime == nil)

    hasher.openAll()
    // One pause without a click is enough.
    library.pauses.endNext()
    #expect(await check.value)
    #expect(try library.hashedFolders() == ["A", "B", "C"])
    // `A` was done, so it isn't checked again.
    #expect(library.fileSystem.listedPaths == ["A", "B", "C", "B", "C"].map {
        library.absolute("Library/" + $0)
    })
    #expect(try library.savedTime == 1_234)
    #expect(!library.model.isCheckingFolders)
}

@MainActor
@Test(.timeLimit(.minutes(5)))
func aCheckGoesOnAfterAnIndexJob() async throws {
    let hasher = BlockingAppHasher(fingerprint: try rescanFingerprint(), blocking: [1])
    let library = try await makeThreeFolders(hasher)
    let gate = AppTestGate()
    defer {
        gate.open()
        hasher.openAll()
        library.remove()
    }
    let model = library.model
    let new = try library.addUnindexedFolder("Library/New")
    let newPath = library.absolute("Library/New")
    library.setFiles([], in: "Library/New")
    library.fileSystem.setBeforeListing { if $0 == newPath { gate.blockUntilOpen() } }
    let check = Task { await model.rescanIndexedFolders() }
    await waitUntil { hasher.isBlocked(on: 1) }

    let indexing = Task { await model.indexFolders([new.id]) }
    await waitUntil { model.isIndexing }
    // However long the job takes, the check waits for it.
    for number in 1...12 {
        await waitUntil { library.pauses.startedCount == number }
        #expect(!model.isScheduledRescanning)
        library.pauses.endNext()
    }
    #expect(hasher.calledPaths.count == 1)
    let status = try #require(model.libraryStatus)
    #expect(status.controls == [.pause, .stopRescan])
    #expect(status.text.hasSuffix(". Checking for changes continues afterwards."))
    #expect(model.canPerform(.stopRescan))

    gate.open()
    hasher.openAll()
    await indexing.value
    #expect(try library.folder("Library/New").indexState == .indexed)
    (1...20).forEach { _ in library.pauses.endNext() }
    #expect(await check.value)
    #expect(try library.hashedFolders() == ["A", "B", "C"])
}

@MainActor
@Test(.timeLimit(.minutes(5)))
func iCanStopACheckThatWaitsToGoOn() async throws {
    let hasher = BlockingAppHasher(fingerprint: try rescanFingerprint(), blocking: [1])
    let library = try await makeThreeFolders(hasher)
    defer {
        hasher.openAll()
        library.remove()
    }
    let model = library.model
    // While something is left to index, the status bar suggests that, and the
    // check is one of the other actions.
    await model.selectFolder(try library.addUnindexedFolder("Library/New").id)
    await model.refreshLibrary()
    #expect(model.canPerform(.start(.checkForChanges)))
    let check = Task { await model.rescanIndexedFolders() }
    await waitUntil { hasher.isBlocked(on: 1) }
    await model.selectFolder(try library.folder("Library/C").id)
    await model.selectFolder(try library.folder("Library/New").id)
    await waitUntil { library.pauses.startedCount == 1 }

    #expect(!model.isRescanning)
    #expect(!model.isWorking)
    let status = try #require(model.libraryStatus)
    #expect(status.text.hasSuffix(", checking for changes"))
    #expect(status.controls.contains(.stopRescan))
    #expect(model.librarySubtitle == "Checking indexed folders for changes")
    #expect(!model.canPerform(.start(.checkForChanges)))
    #expect(await !model.rescanIndexedFolders())

    model.perform(.stopRescan)
    await waitUntil { !model.isCheckingFolders }
    #expect(await check.value)
    #expect(!model.canPerform(.stopRescan))
    #expect(model.canPerform(.start(.checkForChanges)))
    #expect(hasher.calledPaths.count == 1)
    #expect(try library.savedTime == nil)
}

@MainActor
@Test(.timeLimit(.minutes(5)), arguments: [true, false])
func theToolbarOffersToStopOnlyMyOwnCheck(isAutomatic: Bool) async throws {
    let hasher = BlockingAppHasher(fingerprint: try rescanFingerprint(), blocking: [1])
    let library = try await makeThreeFolders(hasher)
    defer {
        hasher.openAll()
        library.remove()
    }
    let model = library.model
    #expect(model.libraryStatus?.controls == [.start(.chooseFolders)])
    // One of the other kind before it doesn't count.
    model.isCheckAutomatic = !isAutomatic
    let check = Task { await model.checkFolders(with: ScheduledRescan(), isAutomatic: isAutomatic) }
    await waitUntil { hasher.isBlocked(on: 1) }
    #expect(model.libraryStatus?.controls
        == (isAutomatic ? [.start(.chooseFolders), .stopRescan] : [.stopRescan]))
    #expect(model.canPerform(.start(.chooseFolders)))
    #expect(model.canPerform(.stopRescan))
    model.perform(.stopRescan)
    #expect(await check.value)
    #expect(model.libraryStatus?.controls == [.start(.chooseFolders)])
}

@MainActor
@Test(.timeLimit(.minutes(5)))
func aCheckThatLosesTheVolumeWhileItWaitsEnds() async throws {
    let hasher = BlockingAppHasher(fingerprint: try rescanFingerprint(), blocking: [1])
    let library = try await makeThreeFolders(hasher)
    defer {
        hasher.openAll()
        library.remove()
    }
    let check = Task { await library.model.rescanIndexedFolders() }
    await waitUntil { hasher.isBlocked(on: 1) }
    await library.model.selectFolder(try library.folder("Library/C").id)

    library.mountResolver.setPath(nil)
    library.pauses.endNext()
    #expect(await !check.value)
    #expect(library.model.rescanError == .volumeUnavailable)
    #expect(!library.model.isCheckingFolders)
    #expect(try library.savedTime == nil)
}

// MARK: - Showing what a check found

/// The check has found another spelling of `Sub` when the user opens `C`.
/// Reading the whole folder list for that must not hold `C` up.
@MainActor
@Test(.timeLimit(.minutes(5)))
func whatACheckFoundIsShownAfterTheOpenedFolder() async throws {
    let hasher = BlockingAppHasher(fingerprint: try rescanFingerprint(), blocking: [2])
    let library = try await makeThreeFolders(hasher, hasSubfolder: true)
    defer {
        hasher.openAll()
        library.remove()
    }
    let model = library.model
    func isShown(_ name: String) -> Bool {
        model.folderRows.contains { $0.folder.displayName == name }
    }
    #expect(isShown("Sub"))
    library.fileSystem.setListing(
        [rescanEntry("a.jpg"), FileEntry(name: "SUB", kind: .directory)],
        at: library.absolute("Library/A")
    )
    let check = Task { await model.rescanIndexedFolders() }
    await waitUntil { hasher.isBlocked(on: 2) }
    let loads = model.loadGeneration

    let gate = AppTestGate()
    defer { gate.open() }
    let folderPath = library.absolute("Library/C")
    library.fileSystem.setBeforeListing { if $0 == folderPath { gate.blockUntilOpen() } }
    let folder = try library.folder("Library/C").id
    let opening = Task { await model.selectFolder(folder) }
    await waitUntil { library.pauses.startedCount == 1 }
    library.pauses.endNext()
    await waitUntil { library.pauses.startedCount == 2 }
    // `C` is still being checked, so nothing else was read meanwhile.
    #expect(model.isRescanning)
    #expect(model.loadGeneration == loads)
    gate.open()
    await opening.value
    #expect(model.loadGeneration == loads)
    #expect(!isShown("SUB"))

    // Stopping ends the check, but what it found is still shown.
    await model.changeChecks?.stop()
    await waitUntil { !model.isCheckingFolders }
    #expect(await check.value)
    #expect(isShown("SUB"))
}

/// Indexing can take hours, so the open folder doesn't wait for its end.
@MainActor
@Test(.timeLimit(.minutes(5)))
func whatACheckFoundInTheOpenFolderIsShownWhileAnIndexJobRuns() async throws {
    let hasher = BlockingAppHasher(fingerprint: try rescanFingerprint(), blocking: [3])
    let library = try await makeThreeFolders(hasher)
    let gate = AppTestGate()
    defer {
        gate.open()
        hasher.openAll()
        library.remove()
    }
    let model = library.model
    func shownNames() -> [String]? { model.folderContents?.items.map(\.displayName) }
    await model.selectFolder(try library.folder("Library/A").id)
    library.setFiles(["a.jpg", "a2.jpg"], in: "Library/A")
    let new = try library.addUnindexedFolder("Library/New")
    let newPath = library.absolute("Library/New")
    library.setFiles([], in: "Library/New")
    library.fileSystem.setBeforeListing { if $0 == newPath { gate.blockUntilOpen() } }
    let check = Task { await model.rescanIndexedFolders() }
    await waitUntil { hasher.isBlocked(on: 3) }

    let indexing = Task { await model.indexFolders([new.id]) }
    await waitUntil { library.pauses.startedCount == 1 && model.isIndexing }
    #expect(shownNames() == ["a.jpg"])
    library.pauses.endNext()
    await waitUntil { library.pauses.startedCount == 2 }
    await waitUntil { shownNames() == ["a.jpg", "a2.jpg"] }
    #expect(model.isIndexing)

    gate.open()
    await indexing.value
    check.cancel()
    _ = await check.value
}

@MainActor
@Test(.timeLimit(.minutes(5)))
func aCheckThatFindsNothingReloadsNeitherTheGridNorTheFolderList() async throws {
    let hasher = BlockingAppHasher(fingerprint: try rescanFingerprint(), blocking: [])
    let library = try await makeThreeFolders(hasher)
    defer { library.remove() }
    await library.model.selectFolder(try library.folder("Library/A").id)
    let revision = library.model.folderSnapshotRevision
    let listReadAt = library.model.folderListReadAt

    #expect(await library.model.rescanIndexedFolders())

    #expect(try library.hashedFolders() == ["A", "B", "C"])
    #expect(library.model.folderSnapshotRevision == revision)
    #expect(library.model.folderListReadAt == listReadAt)
}

// MARK: - Starting next to an opened folder

@MainActor
@Test(.timeLimit(.minutes(5)))
func aCheckDoesNotStartWhileAnOpenedFolderIsBeingChecked() async throws {
    let library = try await makeThreeFolders(
        BlockingAppHasher(fingerprint: try rescanFingerprint(), blocking: [])
    )
    let gate = AppTestGate()
    defer {
        gate.open()
        library.remove()
    }
    let model = library.model
    let folderPath = library.absolute("Library/C")
    library.fileSystem.setBeforeListing { if $0 == folderPath { gate.blockUntilOpen() } }
    let folder = try library.folder("Library/C").id
    let opening = Task { await model.selectFolder(folder) }
    await waitUntil { model.isRescanning }

    let check = Task.immediate { await model.rescanIndexedFolders() }
    gate.open()
    await opening.value
    // A check that was let in would go on now.
    (1...20).forEach { _ in library.pauses.endNext() }
    #expect(await !check.value)
    #expect(library.pauses.startedCount == 0)
}

/// Neither click gets lost, whichever comes first.
@MainActor
@Test(.timeLimit(.minutes(5)), arguments: [false, true])
func aCheckAndAFolderThatStartTogetherBothRun(isFolderFirst: Bool) async throws {
    let library = try await makeThreeFolders(
        BlockingAppHasher(fingerprint: try rescanFingerprint(), blocking: [])
    )
    defer { library.remove() }
    let model = library.model
    let folder = try library.folder("Library/C").id
    await model.selectFolder(folder)
    library.fileSystem.resetCalls()

    // `Task.immediate` runs each one until it waits for `ChangeChecks`.
    func open() -> Task<Void, Never> {
        Task.immediate { await model.rescanFolderOnOpen(folder, using: library.environment) }
    }
    let early = isFolderFirst ? open() : nil
    let check = Task.immediate { await model.rescanIndexedFolders() }
    let opening = early ?? open()
    await opening.value
    #expect(library.fileSystem.listedPaths.contains(library.absolute("Library/C")))
    (1...20).forEach { _ in library.pauses.endNext() }
    #expect(await check.value)
    #expect(library.pauses.startedCount > 0)
    #expect(try library.hashedFolders() == ["A", "B", "C"])
}

// MARK: - Looking again after the check made way

// Making way always takes a moment, also without a check. `Task.immediate` runs an
// action up to there and returns, so the test can change things while it waits.

@MainActor
@Test(.timeLimit(.minutes(5)))
func onlyTheFolderOpenedLastIsRescannedAfterTheCheckMadeWay() async throws {
    let hasher = BlockingAppHasher(fingerprint: try rescanFingerprint(), blocking: [])
    let library = try await makeThreeFolders(hasher)
    defer { library.remove() }
    let model = library.model
    let first = try library.folder("Library/A").id
    let last = try library.folder("Library/B").id
    await model.selectFolder(first)
    library.fileSystem.resetCalls()

    let openingFirst = Task.immediate {
        await model.rescanFolderOnOpen(first, using: library.environment)
    }
    let openingLast = Task.immediate { await model.selectFolder(last) }
    await openingFirst.value
    await openingLast.value

    #expect(library.fileSystem.listedPaths == [library.absolute("Library/B")])
}

@MainActor
@Test(.timeLimit(.minutes(5)))
func openedFolderIsNotRescannedIfIndexingStartedMeanwhile() async throws {
    let hasher = BlockingAppHasher(fingerprint: try rescanFingerprint(), blocking: [])
    let library = try await makeThreeFolders(hasher)
    defer { library.remove() }
    let model = library.model
    let folder = try library.folder("Library/A").id
    await model.selectFolder(folder)
    library.fileSystem.resetCalls()

    let opening = Task.immediate {
        await model.rescanFolderOnOpen(folder, using: library.environment)
    }
    model.isIndexing = true
    await opening.value

    #expect(library.fileSystem.listedPaths.isEmpty)
}

@MainActor
@Test(.timeLimit(.minutes(5)), arguments: [false, true])
func indexActionThatCameTooLateSaysWhy(isAbandoning: Bool) async throws {
    let hasher = BlockingAppHasher(fingerprint: try rescanFingerprint(), blocking: [])
    let library = try await makeThreeFolders(hasher)
    defer { library.remove() }
    let model = library.model
    let folder = try library.folder("Library/A").id
    if isAbandoning {
        _ = try library.environment.chooseIndexScope.execute(.folders([folder]))
    }

    let action = Task.immediate {
        if isAbandoning {
            await model.abandonIndexing()
        } else {
            await model.indexFolders([folder], again: true)
        }
    }
    // Something else started first.
    model.isAddingRootFolder = true
    await action.value

    #expect(model.indexingError == .busy)
    #expect(try library.environment.catalogStore.activeIndexJob() == nil || isAbandoning)
    #expect(try library.environment.catalogStore.activeIndexJob() != nil || !isAbandoning)
}

/// Otherwise it could read the catalog while the job is deleted.
@MainActor
@Test(.timeLimit(.minutes(5)))
func aCheckMakesWayWhenIAbandonAJob() async throws {
    let hasher = BlockingAppHasher(fingerprint: try rescanFingerprint(), blocking: [1])
    let library = try await makeThreeFolders(hasher)
    defer {
        hasher.openAll()
        library.remove()
    }
    let folder = try library.folder("Library/C").id
    _ = try library.environment.chooseIndexScope.execute(.folders([folder]))
    let check = Task { await library.model.rescanIndexedFolders() }
    await waitUntil { hasher.isBlocked(on: 1) }

    await library.model.abandonIndexing()
    await waitUntil { library.pauses.startedCount == 1 || !library.model.isCheckingFolders }
    #expect(library.pauses.startedCount == 1)
    #expect(try library.environment.catalogStore.activeIndexJob() == nil)
    hasher.openAll()
    library.pauses.endNext()
    #expect(await check.value)
}

@MainActor
@Test(.timeLimit(.minutes(5)))
func aCheckGoesOnWhileIChooseFolders() async throws {
    let hasher = BlockingAppHasher(fingerprint: try rescanFingerprint(), blocking: [1])
    let library = try await makeThreeFolders(hasher)
    defer {
        hasher.openAll()
        library.remove()
    }
    let check = Task { await library.model.rescanIndexedFolders() }
    await waitUntil { hasher.isBlocked(on: 1) }

    // The picker is canceled, so nothing needs the check to make way.
    await library.model.chooseFoldersToIndex()
    #expect(library.model.isScheduledRescanning)
    hasher.openAll()
    #expect(await check.value)
    #expect(library.pauses.startedCount == 0)
}

/// While chidori looks for the root folder, before the picker opens.
@MainActor
@Test(.timeLimit(.minutes(5)))
func aCheckThatWaitsDoesNotGoOnWhileIChooseFolders() async throws {
    let hasher = BlockingAppHasher(fingerprint: try rescanFingerprint(), blocking: [1])
    let library = try await makeThreeFolders(hasher)
    let gate = AppTestGate()
    defer {
        gate.open()
        hasher.openAll()
        library.remove()
    }
    let model = library.model
    let check = Task { await model.rescanIndexedFolders() }
    await waitUntil { hasher.isBlocked(on: 1) }
    await model.selectFolder(try library.folder("Library/C").id)
    hasher.openAll()
    await waitUntil { library.pauses.startedCount == 1 }

    library.mountResolver.setBeforeLookup { gate.blockUntilOpen() }
    let choosing = Task.immediate { await model.chooseFoldersToIndex() }
    #expect(model.isChoosingIndexFolders)
    for number in 1...3 {
        await waitUntil { library.pauses.startedCount == number || model.isScheduledRescanning }
        library.pauses.endNext()
    }
    await waitUntil { library.pauses.startedCount == 4 || model.isScheduledRescanning }
    #expect(!model.isScheduledRescanning)

    library.mountResolver.setBeforeLookup(nil)
    gate.open()
    await choosing.value
    library.pauses.endNext()
    #expect(await check.value)
}

/// chidori found a new folder inside a chosen one. The check looks for those itself
/// once it is done.
@MainActor
@Test(.timeLimit(.minutes(5)))
func anIndexJobThatStartsByItselfWaitsForTheCheck() async throws {
    let hasher = BlockingAppHasher(fingerprint: try rescanFingerprint(), blocking: [1])
    let library = try await makeThreeFolders(hasher)
    defer {
        hasher.openAll()
        library.remove()
    }
    let model = library.model
    let writer = try #require(library.environment.catalogStore as? any CatalogWriter)
    let parent = try library.folder("Library/A")
    _ = try writer.upsertFolder(
        volumeID: parent.volumeID, parentID: parent.id,
        path: try RelativePath("Library/A/New"), indexState: .notIndexed
    )
    library.fileSystem.setListing(
        [rescanEntry("a.jpg"), FileEntry(name: "New", kind: .directory)], at: library.absolute("Library/A")
    )
    library.setFiles([], in: "Library/A/New")
    let check = Task { await model.rescanIndexedFolders() }
    await waitUntil { hasher.isBlocked(on: 1) }

    let job = try #require(await model.indexNewChosenFolders(using: library.environment))
    await job.value
    #expect(try library.folder("Library/A/New").indexState == .notIndexed)
    #expect(model.isScheduledRescanning)
    hasher.openAll()
    // A check that was interrupted would go on now.
    (1...20).forEach { _ in library.pauses.endNext() }
    #expect(await check.value)
    #expect(library.pauses.startedCount == 0)
    await waitUntil { (try? library.folder("Library/A/New").indexState) == .indexed }
}

/// The new item is selected while the check finds out that it is a moved photo.
/// The photo keeps its old item, so the selection has to change to that one.
@MainActor
@Test(.timeLimit(.minutes(5)))
func selectionStaysOnAPhotoThatWasRecognized() async throws {
    let hasher = BlockingAppHasher(fingerprint: try rescanFingerprint(), blocking: [])
    let library = try await RescanLibrary(
        listing: [
            "Library/A": [rescanEntry("a.jpg")],
            "Library/B": [rescanEntry("other.jpg", size: 200)],
        ],
        indexed: ["Library/A", "Library/B"],
        hasher: hasher
    )
    defer { library.remove() }
    #expect(await library.model.rescanIndexedFolders())
    let folderA = try library.folder("Library/A")
    let folderB = try library.folder("Library/B")
    let original = try #require(try library.environment.catalogStore.mediaItems(inFolder: folderA.id).first)
    let writer = try #require(library.environment.catalogStore as? any CatalogWriter)
    _ = try writer.setMediaItemColorLabels([original], label: .red)

    library.setFiles([], in: "Library/A")
    library.fileSystem.setListing(
        [rescanEntry("a.jpg"), rescanEntry("other.jpg", size: 200)],
        at: library.absolute("Library/B")
    )
    await library.model.selectFolder(folderB.id)
    let new = try #require(library.model.folderContents?.items.first { $0.displayName == "a.jpg" })
    #expect(new.id != original.id)
    library.model.selectItem(new.id)

    #expect(await library.model.rescanIndexedFolders())
    try #require(library.model.selectedItemID == original.id)
    await waitUntil { library.model.selectedItem?.colorLabel == .red }
    #expect(library.model.selectedItem?.displayName == "a.jpg")
}

/// The folder it left is open, so nothing there takes its place.
@MainActor
@Test(.timeLimit(.minutes(5)))
func selectedItemThatLeftTheFolderIsDeselected() async throws {
    let hasher = BlockingAppHasher(fingerprint: try rescanFingerprint(), blocking: [])
    let library = try await RescanLibrary(
        listing: [
            "Library/A": [rescanEntry("a.jpg")],
            "Library/B": [rescanEntry("other.jpg", size: 200)],
        ],
        indexed: ["Library/A", "Library/B"],
        hasher: hasher
    )
    defer { library.remove() }
    #expect(await library.model.rescanIndexedFolders())
    let folderA = try library.folder("Library/A")
    library.setFiles([], in: "Library/A")
    await library.model.selectFolder(folderA.id)
    let missing = try #require(library.model.folderContents?.items.first)
    #expect(missing.isMissing)
    library.model.selectItem(missing.id)

    library.fileSystem.setListing(
        [rescanEntry("a.jpg"), rescanEntry("other.jpg", size: 200)],
        at: library.absolute("Library/B")
    )
    #expect(await library.model.rescanIndexedFolders())
    #expect(library.model.folderContents?.snapshot.itemIDs.isEmpty == true)
    #expect(library.model.selectedItemID == nil)
}

/// A check recognized a photo, but the window doesn't show that yet. It shows
/// either the photo in its old folder, or the new item that is gone by now.
@MainActor
@Test(.timeLimit(.minutes(5)), arguments: ["Library/A", "Library/B"])
func labelForAPhotoThatMovedMeanwhileIsRefusedAndTheWindowCatchesUp(open: String) async throws {
    let hasher = BlockingAppHasher(fingerprint: try rescanFingerprint(), blocking: [])
    let library = try await RescanLibrary(
        listing: [
            "Library/A": [rescanEntry("a.jpg")],
            "Library/B": [rescanEntry("other.jpg", size: 200)],
        ],
        indexed: ["Library/A", "Library/B"],
        hasher: hasher
    )
    defer { library.remove() }
    #expect(await library.model.rescanIndexedFolders())
    let folderA = try library.folder("Library/A")
    let original = try #require(try library.environment.catalogStore.mediaItems(inFolder: folderA.id).first)

    func moveFile() {
        library.setFiles([], in: "Library/A")
        library.fileSystem.setListing(
            [rescanEntry("a.jpg"), rescanEntry("other.jpg", size: 200)],
            at: library.absolute("Library/B")
        )
    }
    if open == "Library/B" { moveFile() }
    await library.model.selectFolder(try library.folder(open).id)
    let shown = try #require(library.model.folderContents?.items.first { $0.displayName == "a.jpg" })
    library.model.selectItem(shown.id)
    moveFile()
    var check = ScheduledRescan()
    try await library.environment.indexer.rescanScheduledFolders(&check)

    await library.model.setSelectedItemLabel(.red)
    #expect(library.model.labelError == .itemMoved)
    #expect(try library.environment.catalogStore.mediaItems(ids: [original.id]).map(\.colorLabel) == [nil])
    let names = library.model.folderContents?.items.map(\.displayName)
    #expect(names == (open == "Library/A" ? [] : ["a.jpg", "other.jpg"]))
    #expect(library.model.folderContents?.snapshot.itemIDs.contains(original.id) == (open == "Library/B"))
}

/// An earlier check was interrupted before it compared the moved photo, so the next
/// one recognizes it first. Then it hashes for a long time.
@MainActor
@Test(.timeLimit(.minutes(5)))
func whatACheckMatchedAtItsStartIsShownWhileItGoesOn() async throws {
    let hasher = BlockingAppHasher(fingerprint: try rescanFingerprint(), blocking: [3])
    let library = try await RescanLibrary(
        listing: [
            "Library/A": [rescanEntry("a.jpg")],
            "Library/B": [rescanEntry("other.jpg", size: 200)],
        ],
        indexed: ["Library/A", "Library/B"],
        hasher: hasher
    )
    defer {
        hasher.openAll()
        library.remove()
    }
    let model = library.model
    #expect(await model.rescanIndexedFolders())
    let folderA = try library.folder("Library/A")
    let folderB = try library.folder("Library/B")
    let original = try #require(try library.environment.catalogStore.mediaItems(inFolder: folderA.id).first)
    library.setFiles([], in: "Library/A")
    library.fileSystem.setListing(
        [rescanEntry("a.jpg"), rescanEntry("other.jpg", size: 200)],
        at: library.absolute("Library/B")
    )
    await model.selectFolder(folderB.id)
    let new = try #require(model.folderContents?.items.first { $0.displayName == "a.jpg" })
    #expect(new.id != original.id)
    let writer = try #require(library.environment.catalogStore as? any CatalogWriter)
    try writer.upsertMediaItems([MediaItemDraft(
        volumeID: new.volumeID, folderID: new.folderID, kind: new.kind, path: new.path,
        metadata: new.metadata, fileSize: new.fileSize, modifiedAt: new.modifiedAt,
        dateAdded: new.dateAdded, contentFingerprint: try rescanFingerprint(), isProvisional: true
    )])
    model.selectItem(new.id)

    let check = Task { await model.rescanIndexedFolders() }
    await waitUntil { hasher.isBlocked(on: 3) }
    await waitUntil { model.selectedItem?.id == original.id }
    #expect(model.isScheduledRescanning)
    await model.setSelectedItemLabel(.red)
    #expect(model.labelError == nil)
    #expect(try library.environment.catalogStore.mediaItems(ids: [original.id]).map(\.colorLabel) == [.red])

    hasher.openAll()
    #expect(await check.value)
    #expect(model.selectedItem?.colorLabel == .red)
}
