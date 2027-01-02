// Covers features/browsing/folder-tree.feature.
import Foundation
import Testing
import ChidoriDomain
import ChidoriServices
import TestSupport
@testable import ChidoriApp

private let libraryPath = "/Volumes/Test/Library"

private func folder(_ name: String) -> FileEntry {
    FileEntry(name: name, kind: .directory)
}

private func photo(_ name: String) -> FileEntry {
    FileEntry(name: name, kind: .regularFile, fileSize: 100, modifiedAt: 1_000)
}

/// A library whose root folder was just added. It has the folders Trip and
/// Work; Trip has the folder Day.
@MainActor
private struct NewLibrary {
    let directory: URL
    let fileSystem = FakeFileSystem([
        libraryPath: [folder("Trip"), folder("Work"), folder(".hidden"), photo("a.jpg")],
        libraryPath + "/Trip": [folder("Day"), photo("t.jpg")],
        libraryPath + "/Work": [photo("w.jpg")],
    ])
    let mountResolver = FakeMountResolver(path: "/Volumes/Test")
    let environment: AppEnvironment
    let model: AppModel

    init() async throws {
        directory = try makeTemporaryDirectory()
        let environment = try makeTestEnvironment(
            databaseURL: directory.appendingPathComponent("Chidori/catalog.sqlite"),
            fileSystem: fileSystem,
            mountResolver: mountResolver
        )
        self.environment = environment
        try addLibraryRoot(to: environment)
        model = Self.makeModel(environment)
        await model.start()
    }

    static func makeModel(_ environment: AppEnvironment) -> AppModel {
        AppModel(
            openEnvironment: { environment },
            pollInterval: .milliseconds(5),
            folderListInterval: .seconds(3_600),
            scheduledRescansEnabled: false
        )
    }

    func remove() {
        try? FileManager.default.removeItem(at: directory)
    }

    func id(_ path: String) throws -> Int64 {
        try #require(model.folderRows.first { $0.folder.path.displayPath == path }?.folder.id)
    }

    /// The rows of the tree from top to bottom, as path and depth.
    var rows: [String] { model.folderRows.map { "\($0.depth) \($0.folder.path.displayPath)" } }
}

@MainActor
@Test func libraryCanBeExploredWithoutIndexingAnything() async throws {
    let library = try await NewLibrary()
    defer { library.remove() }
    let model = library.model
    #expect(model.folderNodes.first?.mayHaveChildren == true)

    #expect(await model.listSubfolders(of: try library.id("Library")))
    #expect(library.rows == ["0 Library", "1 Library/Trip", "1 Library/Work"])
    #expect(model.folderNodes.first?.children.map(\.mayHaveChildren) == [true, true])
    #expect(model.folderNodes.first?.children.first?.mark?.text == "Not indexed")

    #expect(await model.listSubfolders(of: try library.id("Library/Trip")))
    #expect(await model.listSubfolders(of: try library.id("Library/Work")))
    #expect(library.rows == ["0 Library", "1 Library/Trip", "2 Library/Trip/Day", "1 Library/Work"])
    #expect(model.folderNodes.first?.children.last?.mayHaveChildren == false)

    // The counts in the details follow.
    await waitUntil { model.currentSnapshot?.coverage?.notIndexedFolderCount == 4 }
    #expect(model.currentSnapshot?.coverage?.notIndexedFolderCount == 4)
    #expect(!model.isIndexing)
    #expect(model.folderListingError == nil)
    #expect(!library.fileSystem.listedOnMainThread)
    #expect(try library.environment.catalogStore.folders().flatMap {
        try library.environment.catalogStore.mediaItems(inFolder: $0.id)
    }.isEmpty)
}

@MainActor
@Test func knownFoldersAreThereAtOnceAfterReopening() async throws {
    let library = try await NewLibrary()
    defer { library.remove() }
    #expect(await library.model.listSubfolders(of: try library.id("Library")))
    library.fileSystem.resetCalls()

    let environment = library.environment
    let reopened = NewLibrary.makeModel(environment)
    await reopened.start()
    #expect(reopened.folderRows.map(\.folder.displayName) == ["Library", "Trip", "Work"])
    #expect(library.fileSystem.listedPaths.isEmpty)

    library.fileSystem.setListing([folder("New"), folder("Trip"), folder("Work")], at: libraryPath)
    #expect(await reopened.listSubfolders(of: try library.id("Library")))
    #expect(reopened.folderRows.map(\.folder.displayName) == ["Library", "New", "Trip", "Work"])
}

@MainActor
@Test func otherFoldersOpenWhileAListingIsBlocked() async throws {
    let library = try await NewLibrary()
    defer { library.remove() }
    let model = library.model
    #expect(await model.listSubfolders(of: try library.id("Library")))
    let gate = AppTestGate()
    defer { gate.open() }
    let blocked = OpenCounter()
    library.fileSystem.setBeforeListing { path in
        if path.hasSuffix("/Trip") {
            blocked.increment()
            gate.blockUntilOpen()
        }
    }

    let tripID = try library.id("Library/Trip")
    let slow = Task { await model.listSubfolders(of: tripID) }
    await waitUntil { blocked.value == 1 }
    let workID = try library.id("Library/Work")
    await model.selectFolder(workID)
    #expect(model.folderContents?.folder?.id == workID)
    #expect(await model.listSubfolders(of: workID))
    #expect(library.fileSystem.listedPaths.last == libraryPath + "/Work")

    gate.open()
    #expect(await slow.value)
    #expect(library.rows.contains("2 Library/Trip/Day"))
    #expect(model.selectedFolderID == workID)
}

@MainActor
@Test func outageDuringAnExpansionIsExplainedAndLosesNothing() async throws {
    let library = try await NewLibrary()
    defer { library.remove() }
    let model = library.model
    #expect(await model.listSubfolders(of: try library.id("Library")))
    let before = try library.environment.catalogStore.folders()
    let tripID = try library.id("Library/Trip")

    library.mountResolver.setPath(nil)
    #expect(await model.listSubfolders(of: tripID) == false)
    #expect(model.folderListingError?.reason == .volumeUnavailable)
    library.mountResolver.setPath("/Volumes/Test")

    let problems: [(FileSystemError, AppModel.FolderListingError.Reason)] = [
        (.unavailable, .volumeDisconnected),
        (.permissionDenied, .permissionDenied),
        (.timedOut, .timedOut),
        (.notFound, .notFound),
        (.ioFailure(5), .failed),
    ]
    for (error, reason) in problems {
        library.fileSystem.setFailure(error, at: libraryPath + "/Trip")
        #expect(await model.listSubfolders(of: tripID) == false)
        #expect(model.folderListingError == .init(folderName: "Trip", reason: reason))
        #expect(library.rows == ["0 Library", "1 Library/Trip", "1 Library/Work"])
    }
    #expect(try library.environment.catalogStore.folders() == before)
    #expect(model.indexingError == nil)

    library.fileSystem.setFailure(nil, at: libraryPath + "/Trip")
    #expect(await model.listSubfolders(of: tripID))
    #expect(model.folderListingError == nil)
    #expect(library.rows.contains("2 Library/Trip/Day"))
}

@Test func everyListingProblemHasItsOwnPlainText() {
    let reasons: [AppModel.FolderListingError.Reason] = [
        .volumeUnavailable, .volumeDisconnected, .permissionDenied, .timedOut, .notFound, .failed,
    ]
    let texts = reasons.map { AppModel.FolderListingError(folderName: "Trip", reason: $0).userMessage }
    #expect(Set(texts).count == reasons.count)
    #expect(texts.allSatisfy { $0.contains("again") })
}

@MainActor
@Test func messageAboutAListingCanBeDismissed() async throws {
    let library = try await NewLibrary()
    defer { library.remove() }
    library.fileSystem.setFailure(.permissionDenied, at: libraryPath)
    #expect(await library.model.listSubfolders(of: try library.id("Library")) == false)
    library.model.dismissFolderListingError()
    #expect(library.model.folderListingError == nil)
}

/// The tree shows what was found, although it otherwise follows a running job
/// only every hour in this test.
@MainActor
@Test func foldersFoundWhileIndexingAppearAtOnce() async throws {
    let library = try await NewLibrary()
    defer { library.remove() }
    let model = library.model
    #expect(await model.listSubfolders(of: try library.id("Library")))
    let gate = AppTestGate()
    defer { gate.open() }
    let blocked = OpenCounter()
    library.fileSystem.setBeforeListing { path in
        if path.hasSuffix("/Work") {
            blocked.increment()
            gate.blockUntilOpen()
        }
    }
    let workID = try library.id("Library/Work")
    let job = Task { await model.indexFolders([workID]) }
    await waitUntil { blocked.value == 1 }

    #expect(await model.listSubfolders(of: try library.id("Library/Trip")))
    #expect(library.rows.contains("2 Library/Trip/Day"))
    #expect(model.isIndexing)

    gate.open()
    await job.value
    #expect(model.indexingError == nil)
    #expect(model.finishedIndexing?.processedFolderCount == 1)
    #expect(library.rows.contains("2 Library/Trip/Day"))
}

/// Uses real files, because this is about how long a real listing takes.
@MainActor
@Test func folderWithTenThousandPhotosCanBeExpanded() async throws {
    let directory = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let root = directory.appendingPathComponent("Library", isDirectory: true)
    try FileManager.default.createDirectory(
        at: root.appendingPathComponent("Edited"), withIntermediateDirectories: true
    )
    for number in 0..<10_000 {
        FileManager.default.createFile(atPath: root.path + "/IMG_\(number).jpg", contents: nil)
    }
    let mountResolver = FakeMountResolver(path: directory.path)
    let environment = try AppEnvironment.open(
        databaseURL: directory.appendingPathComponent("Chidori/catalog.sqlite"),
        mountResolver: mountResolver,
        connection: FakeVolumeConnection(mountResolver: mountResolver),
        thumbnailCacheDirectoryURL: directory.appendingPathComponent("Thumbnails")
    )
    try addLibraryRoot(to: environment)
    let model = NewLibrary.makeModel(environment)
    await model.start()

    let rootID = try #require(model.selectedFolderID)
    #expect(await model.listSubfolders(of: rootID))
    #expect(model.folderRows.map(\.folder.displayName) == ["Library", "Edited"])
    #expect(try environment.catalogStore.mediaItems(inFolder: rootID).isEmpty)
}

@MainActor
@Test func deletedFolderLeavesTheTreeWhenItsParentIsExpanded() async throws {
    let library = try await NewLibrary()
    defer { library.remove() }
    let model = library.model
    #expect(await model.listSubfolders(of: try library.id("Library")))
    // A known photo, so that a folder can go missing at all.
    await model.indexFolders([try library.id("Library/Work")])

    library.fileSystem.setListing([folder("Work")], at: libraryPath)
    let gate = AppTestGate()
    defer { gate.open() }
    let lookups = OpenCounter()
    library.fileSystem.setBeforeLookup { _ in
        lookups.increment()
        gate.blockUntilOpen()
    }
    // The row says "Loading…" until this returns, so it must not wait for the
    // lookup of the deleted folder.
    let rootID = try library.id("Library")
    let listed = OpenCounter()
    Task {
        #expect(await model.listSubfolders(of: rootID))
        listed.increment()
    }
    await waitUntil { lookups.value == 1 && listed.value == 1 }
    #expect(lookups.value == 1)
    #expect(listed.value == 1)

    gate.open()
    await waitUntil { library.rows == ["0 Library", "1 Library/Work"] }
    #expect(library.rows == ["0 Library", "1 Library/Work"])
}

/// Something new is saved about the folder during each listing, so none of them counts. The subfolders
/// that are known stay, and the user can try again.
@MainActor
@Test func folderThatKeepsChangingCanBeExpandedAgain() async throws {
    let library = try await NewLibrary()
    defer { library.remove() }
    let model = library.model
    #expect(await model.listSubfolders(of: try library.id("Library")))
    let tripID = try library.id("Library/Trip")
    #expect(await model.listSubfolders(of: tripID))
    let store = library.environment.catalogStore
    let writer = try #require(store as? any CatalogWriter)
    let trip = try #require(try store.folder(id: tripID))
    let saved = OpenCounter()
    library.fileSystem.setBeforeListing { path in
        guard path.hasSuffix("/Trip"), let new = try? RelativePath("Library/Trip/Saved\(saved.value)") else { return }
        saved.increment()
        _ = try? writer.upsertFolder(
            volumeID: trip.volumeID, parentID: trip.id, path: new, otherName: nil, foundBy: .other)
    }

    #expect(await model.listSubfolders(of: tripID) == false)
    #expect(model.folderListingError?.userMessage
        == "Couldn't look inside “Trip”. Expand it again to try once more.")
    #expect(library.rows.contains("2 Library/Trip/Day"))

    library.fileSystem.setBeforeListing { _ in }
    #expect(await model.listSubfolders(of: tripID))
    #expect(model.folderListingError == nil)
}

/// A long check tells the window what it found only once a part of it is done. Until then, only the catalog has
/// it, and the listing that the user waits for is thrown away, because the check has indexed the folder.
@MainActor
@Test(.timeLimit(.minutes(5)))
func folderThatACheckIndexedWhileItWasExpandedShowsWhatTheCheckFound() async throws {
    let library = try await NewLibrary()
    defer { library.remove() }
    let model = library.model
    let fileSystem = library.fileSystem
    fileSystem.setListing([], at: libraryPath + "/Trip/Day")
    await model.indexEverything()
    let tripID = try library.id("Library/Trip")
    let store = library.environment.catalogStore
    // As after a check that couldn't read it. So expanding it lists it.
    _ = try #require(store as? any CatalogWriter).markFolderStale(folderID: tripID)
    await model.loadLibrary(using: library.environment, refreshing: .folderList)
    fileSystem.setListing([folder("Day"), folder("New"), photo("t.jpg")], at: libraryPath + "/Trip")
    fileSystem.setListing([], at: libraryPath + "/Trip/New")
    // The check finds this one after the folder, and tells the window itself.
    fileSystem.setListing([folder("Later"), photo("w.jpg")], at: libraryPath + "/Work")
    fileSystem.setListing([], at: libraryPath + "/Work/Later")
    let expansion = AppTestGate()
    let check = AppTestGate()
    defer {
        expansion.open()
        check.open()
    }
    let tripListings = OpenCounter()
    let workListings = OpenCounter()
    fileSystem.setBeforeListing { path in
        if path.hasSuffix("/Trip") {
            tripListings.increment()
            if tripListings.value == 1 { expansion.blockUntilOpen() }
        } else if path.hasSuffix("/Work") {
            workListings.increment()
            check.blockUntilOpen()
        }
    }

    let expanding = Task { await model.listSubfolders(of: tripID) }
    await waitUntil { tripListings.value == 1 }
    let checking = Task { await model.rescanIndexedFolders() }
    await waitUntil { workListings.value == 1 }
    #expect(try store.folder(id: tripID)?.indexState == .indexed)
    #expect(!library.rows.contains("2 Library/Trip/New"))

    expansion.open()
    #expect(await expanding.value)
    #expect(library.rows.contains("2 Library/Trip/New"))
    #expect(model.isScheduledRescanning)

    check.open()
    #expect(await checking.value)
    #expect(library.rows.contains("2 Library/Work/Later"))
}

/// The same for a folder whose subfolders nobody had looked for, with an index job. If it turns out to have
/// none, its triangle must not stay open with nothing below.
@MainActor
@Test(.timeLimit(.minutes(5)), arguments: [[], ["New"]])
func folderIndexedWhileItWasExpandedShowsItsSubfoldersOrLosesItsTriangle(names: [String]) async throws {
    let library = try await NewLibrary()
    defer { library.remove() }
    let model = library.model
    #expect(await model.listSubfolders(of: try library.id("Library")))
    let workID = try library.id("Library/Work")
    library.fileSystem.setListing(names.map(folder) + [photo("w.jpg")], at: libraryPath + "/Work")
    library.fileSystem.setListing([], at: libraryPath + "/Work/New")
    let gate = AppTestGate()
    defer { gate.open() }
    let listings = OpenCounter()
    library.fileSystem.setBeforeListing { path in
        guard path.hasSuffix("/Work") else { return }
        listings.increment()
        if listings.value == 1 { gate.blockUntilOpen() }
    }

    let expanding = Task { await model.listSubfolders(of: workID) }
    await waitUntil { listings.value == 1 }
    // Without the window, which hears of it later.
    _ = try library.environment.chooseIndexScope.execute(.folders([workID]))
    _ = try await library.environment.indexer.runNextJob()
    #expect(model.folderNodes.first?.children.last?.mayHaveChildren == true)
    gate.open()
    #expect(await expanding.value)

    let work = try #require(model.folderNodes.first?.children.last)
    #expect(work.children.map(\.title) == names)
    #expect(!work.mayHaveChildren)
}

/// The triangle comes back when the folder above is listed.
@MainActor
@Test func folderThatWasEmptyCanBeExpandedAgain() async throws {
    let library = try await NewLibrary()
    defer { library.remove() }
    let model = library.model
    #expect(await model.listSubfolders(of: try library.id("Library")))
    #expect(await model.listSubfolders(of: try library.id("Library/Work")))
    #expect(model.folderNodes.first?.children.last?.mayHaveChildren == false)

    library.fileSystem.setListing([folder("Edited")], at: libraryPath + "/Work")
    #expect(await model.listSubfolders(of: try library.id("Library")))
    #expect(model.folderNodes.first?.children.last?.mayHaveChildren == true)
    #expect(await model.listSubfolders(of: try library.id("Library/Work")))
    #expect(library.rows.contains("2 Library/Work/Edited"))
}

/// An outage can look like an empty folder. The root has no parent whose listing
/// would make it expandable again.
@MainActor
@Test func rootFolderThatLookedEmptyCanBeExpandedAgain() async throws {
    let library = try await NewLibrary()
    defer { library.remove() }
    let model = library.model
    library.fileSystem.setListing([], at: libraryPath)
    #expect(await model.listSubfolders(of: try library.id("Library")))
    #expect(library.rows == ["0 Library"])
    #expect(model.folderNodes.first?.mayHaveChildren == true)

    library.fileSystem.setListing([folder("Trips")], at: libraryPath)
    #expect(await model.listSubfolders(of: try library.id("Library")))
    #expect(library.rows == ["0 Library", "1 Library/Trips"])
}

/// While indexing runs, the shown list may have been read after the listing.
@MainActor
@Test func listingDoesNotTurnBackWhatTheTreeShows() throws {
    func folder(
        _ id: Int64, _ path: String, _ state: IndexState, isMissing: Bool = false, isKnown: Bool = false
    ) throws -> Folder {
        try Folder(
            id: id, volumeID: 1, parentID: id == 1 ? nil : 1, path: try RelativePath(path),
            indexState: state, lastCheckedAt: state == .indexed ? 5 : nil,
            isMissing: isMissing, subfoldersKnown: isKnown
        )
    }
    let list = FolderList(rows: [
        LibraryFolderRow(folder: try folder(1, "Library", .indexed), depth: 0),
        LibraryFolderRow(folder: try folder(2, "Library/B", .indexed, isKnown: true), depth: 1),
        LibraryFolderRow(folder: try folder(3, "Library/D", .stale, isMissing: true), depth: 1),
        LibraryFolderRow(folder: try folder(7, "Library/F", .notIndexed, isKnown: true), depth: 1),
        LibraryFolderRow(folder: try folder(8, "Library/G", .notIndexed, isKnown: true), depth: 1),
    ])
    let shown = list.showing(SubfolderListing(
        folder: try folder(1, "Library", .indexing),
        subfolders: [
            try folder(2, "Library/B", .notIndexed),
            try folder(3, "Library/D", .stale),
            try folder(4, "Library/A", .notIndexed),
            try folder(5, "Library/C", .notIndexed),
            try folder(6, "Library/E", .notIndexed),
            try folder(7, "Library/F", .notIndexed),
            try folder(8, "Library/G", .notIndexed, isKnown: true),
        ],
        changed: [],
        absent: []
    ))
    #expect(shown.rows.map(\.folder.displayName) == ["Library", "A", "B", "C", "D", "E", "F", "G"])
    #expect(shown.rows.map(\.folder.indexState)
        == [.indexed, .notIndexed, .indexed, .notIndexed, .stale, .notIndexed, .notIndexed, .notIndexed])
    // Bringing D back is left to `updateKnownSubfolders`, which looks it up.
    #expect(shown.rows.filter(\.folder.isMissing).map(\.folder.displayName) == ["D"])
    // F was empty once, and may have subfolders by now.
    #expect(shown.rows.filter(\.folder.subfoldersKnown).map(\.folder.displayName) == ["Library", "B", "G"])
}
