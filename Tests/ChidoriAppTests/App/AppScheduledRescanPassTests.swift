// Covers scheduled rescan passes in features/app/scheduled-rescans.feature.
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

    func quickFingerprint(atPath path: String) throws -> ContentFingerprint {
        let call = lock.withLock {
            paths.append(path)
            return paths.count
        }
        guard let gate = gates[call] else {
            return fingerprint
        }
        lock.withLock { blockedCall = call }
        gate.blockUntilOpen()
        lock.withLock {
            if blockedCall == call {
                blockedCall = nil
            }
        }
        return fingerprint
    }
}

@MainActor
private struct RescanLibrary {
    let directory: URL
    let environment: AppEnvironment
    let fileSystem: FakeFileSystem
    let model: AppModel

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
            pollInterval: .milliseconds(5),
            scheduledRescansEnabled: false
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
func stoppingScheduledRescanKeepsFoldersIndexedAndKeepsWhatWasHashed() async throws {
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

    let rescan = Task { await library.model.rescanIndexedFolders(policy: .scheduled) }
    await waitUntil { hasher.isBlocked(on: 2) }
    #expect(hasher.isBlocked(on: 2))
    rescan.cancel()
    hasher.openAll()
    _ = await rescan.value

    #expect(try library.environment.catalogStore.folder(id: folderA.id)?.indexState == .indexed)
    #expect(try library.environment.catalogStore.folder(id: folderB.id)?.indexState == .indexed)
    let itemsA = try library.environment.catalogStore.mediaItems(inFolder: folderA.id)
    #expect(itemsA.allSatisfy { $0.contentFingerprint != nil })
}

@MainActor
@Test(.timeLimit(.minutes(5)))
func startingIndexJobDuringScheduledRescanIndexesFolderWithinOneFolder() async throws {
    let hasher = BlockingAppHasher(fingerprint: try rescanFingerprint(), blocking: [1])
    let library = try await RescanLibrary(
        listing: [
            "Library/A": [rescanEntry("a.jpg")],
            "Library/C": [rescanEntry("c.jpg")],
        ],
        indexed: ["Library/A"],
        hasher: hasher
    )
    defer {
        hasher.openAll()
        library.remove()
    }
    let folderA = try library.folder("Library/A")
    try library.setChecked(folderA, at: 100)
    let folderC = try library.addUnindexedFolder("Library/C")

    let rescan = Task { await library.model.rescanIndexedFolders(policy: .scheduled) }
    await waitUntil { hasher.isBlocked(on: 1) }
    #expect(hasher.isBlocked(on: 1))
    await library.model.indexFolders([folderC.id])
    await waitUntil {
        (try? library.environment.catalogStore.folder(id: folderC.id)?.indexState) == .indexed
    }
    let stateC = try library.environment.catalogStore.folder(id: folderC.id)?.indexState
    hasher.openAll()
    rescan.cancel()
    _ = await rescan.value
    #expect(stateC == .indexed)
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

    let rescan = Task { await library.model.rescanIndexedFolders(policy: .scheduled) }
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
func scheduledRescanChecksFoldersCheckedLongestAgoFirst() async throws {
    let hasher = BlockingAppHasher(fingerprint: try rescanFingerprint(), blocking: [])
    let library = try await RescanLibrary(
        listing: [
            "Library/A": [rescanEntry("a.jpg")],
            "Library/Z": [rescanEntry("z.jpg")],
        ],
        indexed: ["Library/A", "Library/Z"],
        hasher: hasher
    )
    defer { library.remove() }
    let folderA = try library.folder("Library/A")
    let folderZ = try library.folder("Library/Z")
    try library.setChecked(folderZ, at: 100)
    try library.setChecked(folderA, at: 200)

    #expect(await library.model.rescanIndexedFolders(policy: .scheduled))
    #expect(hasher.calledPaths == [
        library.absolute("Library/Z/z.jpg"),
        library.absolute("Library/A/a.jpg"),
    ])
    #expect(try library.folder("Library/Z").lastCheckedAt == 1_234)
    #expect(try library.folder("Library/A").lastCheckedAt == 1_234)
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

    let rescan = Task { await library.model.rescanIndexedFolders(policy: .scheduled) }
    await waitUntil { hasher.isBlocked(on: 2) }
    #expect(hasher.isBlocked(on: 2))
    let status = try #require(library.model.libraryStatus)
    #expect(status.controls.contains(.stopRescan))
    #expect(library.model.canPerform(.stopRescan))
    #expect(library.model.libraryMenu.joined().contains { $0.control == .stopRescan })

    library.model.perform(.stopRescan)
    await waitUntil { !library.model.isRescanning }
    let stateA = try library.environment.catalogStore.folder(id: folderA.id)?.indexState
    let stateB = try library.environment.catalogStore.folder(id: folderB.id)?.indexState
    let itemsA = try library.environment.catalogStore.mediaItems(inFolder: folderA.id)
    hasher.openAll()
    rescan.cancel()
    _ = await rescan.value

    #expect(!library.model.isScheduledRescanning)
    #expect(!library.model.canPerform(.stopRescan))
    #expect(stateA == .indexed)
    #expect(stateB == .indexed)
    #expect(itemsA.allSatisfy { $0.contentFingerprint != nil })
}

// MARK: - A check that made way goes on by itself

/// Three indexed folders with one photo each. `A` was checked longest ago.
@MainActor
private func makeThreeFolders(_ hasher: BlockingAppHasher) async throws -> RescanLibrary {
    let library = try await RescanLibrary(
        listing: [
            "Library/A": [rescanEntry("a.jpg")],
            "Library/B": [rescanEntry("b.jpg")],
            "Library/C": [rescanEntry("c.jpg")],
        ],
        indexed: ["Library/A", "Library/B", "Library/C"],
        hasher: hasher
    )
    for (index, name) in ["A", "B", "C"].enumerated() {
        try library.setChecked(library.folder("Library/" + name), at: Int64(100 * (index + 1)))
    }
    return library
}

@MainActor
@Test(.timeLimit(.minutes(5)))
func aCheckGoesOnAfterIOpenAFolder() async throws {
    let hasher = BlockingAppHasher(fingerprint: try rescanFingerprint(), blocking: [1])
    let library = try await makeThreeFolders(hasher)
    defer {
        hasher.openAll()
        library.remove()
    }
    let check = Task { await library.model.rescanIndexedFolders(policy: .scheduled) }
    await waitUntil { hasher.isBlocked(on: 1) }

    await library.model.selectFolder(try library.folder("Library/C").id)
    hasher.openAll()

    #expect(await check.value)
    #expect(try library.hashedFolders() == ["A", "B", "C"])
}

@MainActor
@Test(.timeLimit(.minutes(5)))
func aCheckGoesOnAfterAnIndexJob() async throws {
    let hasher = BlockingAppHasher(fingerprint: try rescanFingerprint(), blocking: [1])
    let library = try await makeThreeFolders(hasher)
    defer {
        hasher.openAll()
        library.remove()
    }
    let new = try library.addUnindexedFolder("Library/New")
    let check = Task { await library.model.rescanIndexedFolders(policy: .scheduled) }
    await waitUntil { hasher.isBlocked(on: 1) }

    await library.model.indexFolders([new.id])
    #expect(try library.folder("Library/New").indexState == .indexed)
    hasher.openAll()

    #expect(await check.value)
    #expect(try library.hashedFolders() == ["A", "B", "C"])
}
