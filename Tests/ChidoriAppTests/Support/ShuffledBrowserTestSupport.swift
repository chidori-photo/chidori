import Foundation
import Testing
import ChidoriDomain
import ChidoriServices
import TestSupport
@testable import ChidoriApp

/// The real catalog for ordering sessions, but a test can hold its reads or make
/// them fail. A held read has already read the catalog, so later changes aren't in
/// its result. Canceling the request ends it, as in the real one.
final class GatedShuffleCatalog: ShuffleCatalog, @unchecked Sendable {
    let base: any ShuffleCatalog
    private let test = TestInCharge()
    private let lock = NSLock()
    private var holdsOrders = false
    private var holdsRefreshes = false
    private var held = 0
    private var orders = 0
    private var failure: (any Error)?
    private var failuresLeft = 0

    init(base: any ShuffleCatalog) {
        self.base = base
    }

    /// Whether a read waits right now.
    var isHolding: Bool { lock.withLock { held > 0 } }
    /// How many orders were read so far.
    var orderReads: Int { lock.withLock { orders } }

    func hold(orders: Bool = false, refreshes: Bool = false) {
        lock.withLock {
            holdsOrders = orders
            holdsRefreshes = refreshes
        }
    }

    func release() { hold() }

    /// Makes orders fail, but not forever: if the app tried again without end, the
    /// test would never finish and fill the memory. This way it goes on and fails.
    func setOrderFailure(_ error: (any Error)?) {
        lock.withLock {
            failure = error
            failuresLeft = 20
        }
    }

    private func nextFailure() -> (any Error)? {
        lock.withLock {
            guard failuresLeft > 0 else { return nil }
            failuresLeft -= 1
            return failure
        }
    }

    private func wait(
        while isHeld: () -> Bool, checkCancellation: () throws -> Void
    ) throws {
        lock.withLock { held += 1 }
        defer { lock.withLock { held -= 1 } }
        guard isHeld() else { return }
        // A forgotten release makes the test fail instead of hanging it. It also
        // ends the hold, so that an app that tries again without end gets its order.
        let deadline = SuspendingClock.now + hangLimit
        try BlockedPoolThreads.shared.hold(for: test) {
            while isHeld() {
                try checkCancellation()
                guard SuspendingClock.now < deadline else {
                    test.record("Gave up waiting for a test to release the shuffle catalog")
                    release()
                    throw UnexpectedFailure()
                }
                Thread.sleep(forTimeInterval: 0.001)
            }
        }
    }

    func shuffleInput(
        of population: Population,
        for configuration: ShuffleConfiguration,
        checkCancellation: @escaping @Sendable () throws -> Void
    ) async throws -> PopulationInput {
        if let failure = nextFailure() { throw failure }
        let read = try await base.shuffleInput(
            of: population, for: configuration, checkCancellation: checkCancellation)
        lock.withLock { orders += 1 }
        try wait(while: { lock.withLock { holdsOrders } }, checkCancellation: checkCancellation)
        // Set while this one was held.
        if let failure = nextFailure() { throw failure }
        return read
    }

    func itemIDs(
        of population: Population,
        newerThan itemID: Int64?,
        checkCancellation: @escaping @Sendable () throws -> Void
    ) async throws -> PopulationItemIDs {
        let read = try await base.itemIDs(
            of: population, newerThan: itemID, checkCancellation: checkCancellation)
        try wait(while: { lock.withLock { holdsRefreshes } }, checkCancellation: checkCancellation)
        return read
    }

    func sortedItemIDs(
        of population: Population, by order: StoredSortOrder
    ) async throws -> PopulationItemIDs {
        if let failure = nextFailure() { throw failure }
        let read = try await base.sortedItemIDs(of: population, by: order)
        lock.withLock { orders += 1; held += 1 }
        defer { lock.withLock { held -= 1 } }
        // As in `wait`, but this read is asynchronous.
        let deadline = SuspendingClock.now + hangLimit
        while lock.withLock({ holdsOrders }) {
            guard SuspendingClock.now < deadline else {
                Issue.record("Gave up waiting for a test to release the sorted order")
                release()
                throw UnexpectedFailure()
            }
            // Ends at once when the request is canceled.
            try await Task.sleep(for: .milliseconds(1))
        }
        if let failure = nextFailure() { throw failure }
        return read
    }
}

/// A library with the indexed folders Trip (12 photos), Trip/Day (5) and Other
/// (6). Trip is open. `relaunch` opens the same catalog with the same settings.
@MainActor
final class ShuffledBrowser {
    nonisolated static let library = "/Volumes/Test/Library"

    let directory: URL
    let fileSystem: FakeFileSystem
    let lateGate = AppTestGate()
    /// `remove` opens them. Otherwise a test that fails while it holds up reads would take
    /// their threads from the tests after it.
    var readGates: [ReadGate] = []
    let mount = FakeMountResolver(path: "/Volumes/Test")
    let sortStore: FolderSortPreferenceStore
    let settingsStore: ShuffleSettingsStore
    private let seeds = SeedCounter()
    let stateStore = BrowserStateStore.ephemeral()
    private(set) var environment: AppEnvironment
    private(set) var catalog: GatedShuffleCatalog
    /// Sees the reads of a folder's order and first page.
    private(set) var pages: BrowserReadProbe
    /// Sees the reads of the open folder alone, when a refresh leaves the tree out.
    private(set) var store: BrowserReadProbe
    /// Sees the reads of single photos.
    private(set) var items: BrowserReadProbe
    private(set) var model: AppModel
    let trip: Folder
    let day: Folder
    let other: Folder

    nonisolated static let balanced = ShuffleSettings(configuration: .stratified(by: .folder))

    init(
        order: FolderSortOrder = .random, settings: ShuffleSettings = .uniform, showsSubfolders: Bool = false,
        progressDelay: Duration = .seconds(3_600), pollInterval: Duration = .milliseconds(5),
        folderListInterval: Duration = .seconds(5)
    ) async throws {
        directory = try makeTemporaryDirectory()
        let library = Self.library
        fileSystem = FakeFileSystem([
            library: [Self.folder("Other"), Self.folder("Trip")],
            "\(library)/Trip": [Self.folder("Day")] + Self.photos("t", 12),
            "\(library)/Trip/Day": Self.photos("d", 5),
            "\(library)/Other": Self.photos("o", 6),
        ])
        sortStore = .ephemeral(initial: order, showsSubfolders: showsSubfolders)
        settingsStore = .ephemeral(settings: settings)
        let opened = try Self.open(directory, fileSystem, lateGate, mount, ShuffleSeed(rawValue: 500), seeds)
        try addLibraryRoot(to: opened.environment)
        _ = try opened.environment.chooseIndexScope.execute(.everything)
        _ = try await opened.environment.indexer.runNextJob()
        let folders = try opened.environment.catalogStore.folders()
        func find(_ path: String) throws -> Folder {
            try #require(folders.first { $0.path.displayPath == path })
        }
        trip = try find("Library/Trip")
        day = try find("Library/Trip/Day")
        other = try find("Library/Other")
        (environment, catalog, store, pages, items) = opened
        model = Self.makeModel(
            opened.environment, sortStore, settingsStore, stateStore, progressDelay, pollInterval,
            folderListInterval)
        await model.start()
        await model.selectFolder(trip.id)
    }

    private typealias Opened = (
        environment: AppEnvironment, catalog: GatedShuffleCatalog, store: BrowserReadProbe,
        pages: BrowserReadProbe, items: BrowserReadProbe)

    nonisolated static func folder(_ name: String) -> FileEntry {
        FileEntry(name: name, kind: .directory, fileSize: 0, modifiedAt: 1_000)
    }

    nonisolated static func photos(_ prefix: String, _ count: Int) -> [FileEntry] {
        (0..<count).map {
            FileEntry(
                name: "\(prefix)\(String(format: "%02d", $0)).jpg", kind: .regularFile,
                fileSize: 100, modifiedAt: 1_000 + Int64($0) * 1_000)
        }
    }

    private static func open(
        _ directory: URL, _ fileSystem: FakeFileSystem, _ gate: AppTestGate,
        _ mount: FakeMountResolver, _ seed: ShuffleSeed, _ seeds: SeedCounter
    ) throws -> Opened {
        var environment = try makeTestEnvironment(
            databaseURL: directory.appendingPathComponent("Chidori/catalog.sqlite"),
            fileSystem: fileSystem,
            // A closed gate keeps an index job or rescan running.
            decoder: FakeDecoder(before: { if $0.contains("/Late/") { gate.blockUntilOpen() } }),
            mountResolver: mount)
        let database = try #require(
            environment.catalogStore as? any CatalogStore & CatalogWriter & ShuffleCatalog & KeywordCatalog)
        let catalog = GatedShuffleCatalog(base: database)
        environment.shuffle = ShuffleServices(catalog: catalog, seed: seed) { seeds.next() }
        let store = BrowserReadProbe(base: database)
        environment.catalogStore = store
        let pages = BrowserReadProbe(base: database)
        environment.getFolderContentsPage = GetFolderContentsPage(store: pages, pageSize: 2)
        let items = BrowserReadProbe(base: database)
        environment.undoableChanges = UndoableChanges(
            keywords: database, writer: database, eventLog: nil, newlyAnnotated: { _ in })
        environment.getMediaItems = GetMediaItems(store: items)
        return (environment, catalog, store, pages, items)
    }

    private static func makeModel(
        _ environment: AppEnvironment, _ sortStore: FolderSortPreferenceStore,
        _ settingsStore: ShuffleSettingsStore, _ stateStore: BrowserStateStore,
        _ progressDelay: Duration, _ pollInterval: Duration = .milliseconds(5),
        _ folderListInterval: Duration = .seconds(5), connectionCheckInterval: Duration = .seconds(30)
    ) -> AppModel {
        AppModel(
            openEnvironment: { environment }, pollInterval: pollInterval, folderListInterval: folderListInterval,
            scheduledRescansEnabled: false,
            pauseBetweenConnectionChecks: { try await Task.sleep(for: connectionCheckInterval) },
            sortPreferenceStore: sortStore, shuffleSettingsStore: settingsStore,
            orderProgressDelay: progressDelay, browserStateStore: stateStore,
            browserStateSaveDelay: .zero)
    }

    /// Quits, and opens the catalog again as after a launch. The new model hasn't
    /// started yet.
    ///
    /// - Parameter connectionCheckInterval: By default that of the app.
    func quit(
        progressDelay: Duration = .seconds(3_600), connectionCheckInterval: Duration = .seconds(30)
    ) throws {
        model.flushBrowserStateSave()
        (environment, catalog, store, pages, items) = try Self.open(
            directory, fileSystem, lateGate, mount, seeds.next(), seeds)
        model = Self.makeModel(
            environment, sortStore, settingsStore, stateStore, progressDelay,
            connectionCheckInterval: connectionCheckInterval)
    }

    func relaunch() async throws {
        try quit()
        await model.start()
    }

    // MARK: What is shown

    var shown: [Int64] { model.folderContents?.snapshot.itemIDs ?? [] }

    func ids(in folder: Folder) throws -> [Int64] {
        try environment.catalogStore.mediaItemIDs(inFolder: folder.id, sortedBy: .filename)
    }

    func item(_ id: Int64) throws -> MediaItem {
        try #require(try environment.catalogStore.mediaItems(ids: [id]).first)
    }

    /// The one that all folders and smart collections are shuffled with now. It is 500 at first,
    /// and each reshuffle and each launch takes the next one from 1,000 on.
    var seedInUse: ShuffleSeed {
        get async { await environment.shuffle.sessions.seed }
    }

    /// The random order that the catalog as it is now gives for a folder with the
    /// seed in use, with subfolders if the switch is on.
    func freshOrder(of folder: Folder, _ settings: ShuffleSettings) async throws -> [Int64] {
        let population = Population(
            folderID: folder.id, includesSubfolders: model.showsSubfolders)
        let read = try await catalog.base.shuffleInput(
            of: population, for: settings.configuration, checkCancellation: {})
        return try OrderingSession(
            of: population, read: read, configuration: settings.configuration,
            seed: await seedInUse).snapshot.itemIDs
    }

    /// The order that the catalog has now for the photos of a folder.
    func sortedOrder(
        of folder: Folder, _ order: StoredSortOrder, includesSubfolders: Bool = true
    ) async throws -> [Int64] {
        try await catalog.base.sortedItemIDs(
            of: Population(folderID: folder.id, includesSubfolders: includesSubfolders), by: order).itemIDs
    }

    /// Starts something that needs a new order, and returns once that is being worked
    /// out. It goes on when the test releases the catalog.
    ///
    /// - Parameter byComparing: Whether an order that is there already is only compared with the catalog,
    ///   as Update does with a random one.
    func startHeld(
        byComparing: Bool = false, _ action: @escaping @MainActor (AppModel) async -> Void
    ) async throws -> Task<Void, Never> {
        catalog.hold(orders: !byComparing, refreshes: byComparing)
        var hasEnded = false
        let model = model
        let task = Task {
            await action(model)
            hasEnded = true
        }
        await waitUntil { self.catalog.isHolding || hasEnded }
        try #require(catalog.isHolding, "an order is worked out")
        return task
    }

    // MARK: Changes

    /// Adds a new folder below another one, whose photos an index job or rescan
    /// can only read once `lateGate` is open.
    func addLateFolder(photos: Int = 4) {
        fileSystem.setListing(
            [Self.folder("Day"), Self.folder("Late")] + Self.photos("t", 12),
            at: "\(Self.library)/Trip")
        fileSystem.setListing(Self.photos("l", photos), at: "\(Self.library)/Trip/Late")
    }

    /// Moves a photo on the NAS and in the catalog, as after a rescan that found the
    /// renamed file: it keeps its ID.
    ///
    /// - Parameter other: Has the file that the item stands for afterward, if that is another one.
    func move(_ id: Int64, to folder: Folder, as name: String? = nil, withFileOf other: MediaItem? = nil) throws {
        let item = try item(id)
        let file = other ?? item
        let name = name ?? "moved \(id).jpg"
        let volume = "/Volumes/Test/"
        let old = volume + item.path.displayPath.split(separator: "/").dropLast().joined(separator: "/")
        let new = volume + folder.path.displayPath
        fileSystem.setListing(
            try fileSystem.listDirectory(atPath: old).filter { $0.name != item.displayName }, at: old)
        fileSystem.setListing(
            try fileSystem.listDirectory(atPath: new) + [FileEntry(
                name: name, kind: .regularFile, fileSize: file.fileSize, modifiedAt: file.modifiedAt)],
            at: new)
        let writer = try #require(store.base as? any CatalogWriter)
        _ = try writer.applyRenameMoveAdoptions(markingMissingIDs: [id], adoptions: [
            RenameMoveAdoption(item: try MediaItem(
                id: id, volumeID: item.volumeID, folderID: folder.id, kind: item.kind,
                path: try RelativePath("\(folder.path.displayPath)/\(name)"),
                metadata: file.metadata, fileSize: file.fileSize,
                modifiedAt: file.modifiedAt, dateAdded: item.dateAdded,
                contentFingerprint: other?.contentFingerprint)),
        ])
    }

    func remove() {
        releaseReads()
        lateGate.open()
        try? FileManager.default.removeItem(at: directory)
    }
}

/// Seeds 1,000, 1,001 and so on.
private final class SeedCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var last: UInt64 = 999

    func next() -> ShuffleSeed {
        lock.withLock {
            last += 1
            return ShuffleSeed(rawValue: last)
        }
    }
}

/// What a check does to the catalog, step by step.
extension ShuffledBrowser {
    /// Tells the window what a check found out: the photo of `old` is that of `new`, which has its file
    /// from now on. The next refresh shows it.
    ///
    /// Unlike after a real check, `new` keeps its name, and `old` stays where it is. So a test can say
    /// where both are.
    func report(_ new: Int64, for old: Int64) throws {
        let item = try item(new)
        let folder = try #require([trip, day, other].first { $0.id == item.folderID })
        try move(new, to: folder, as: item.displayName, withFileOf: try self.item(old))
        model.replacedItems.report([old: try self.item(new)])
    }

    /// Another photo is saved under the name of this one, and takes over its item if nobody gave that
    /// anything.
    func saveAnotherFile(_ number: Int64, inPlaceOf id: Int64) throws {
        let item = try item(id)
        let folder = try #require([trip, day, other].first { $0.id == item.folderID })
        try save(number, as: item.displayName, in: folder)
    }

    var writer: any CatalogWriter {
        get throws { try #require(store.base as? any CatalogWriter) }
    }

    /// Saves a photo whose size, time and fingerprint follow from `number`.
    ///
    /// - Parameter hasFile: Whether it is on the NAS too. Without a file, a cell in a window finds that out
    ///   when it makes the thumbnail, and the check that follows marks the photo missing.
    func save(
        _ number: Int64, as name: String, in folder: Folder, isProvisional: Bool = false, hasFile: Bool = false
    ) throws {
        if hasFile {
            let path = "/Volumes/Test/\(folder.path.displayPath)"
            fileSystem.setListing(
                try fileSystem.listDirectory(atPath: path) + [FileEntry(
                    name: name, kind: .regularFile, fileSize: number, modifiedAt: number * 1_000)],
                at: path)
        }
        try writer.upsertMediaItems([MediaItemDraft(
            volumeID: folder.volumeID, folderID: folder.id, kind: .photo,
            path: try RelativePath("\(folder.path.displayPath)/\(name)"),
            metadata: .photo(try PhotoMetadata(captureDate: number)),
            fileSize: number, modifiedAt: number * 1_000, dateAdded: 1,
            contentFingerprint: try ContentFingerprint(
                fileSize: number, sha256: String(repeating: "a", count: 64)),
            isProvisional: isProvisional)])
    }

    /// Marks an item missing and saves its photo `number` as a new one in another folder, or else
    /// in Day under the same name. Returns the new item, and what a check does once it recognizes
    /// the photo.
    func prepareMatch(
        of itemID: Int64, showing number: Int64, as newName: String? = nil, in folder: Folder? = nil
    ) throws -> (new: Int64, match: @Sendable () -> Void) {
        let old = try item(itemID)
        let (name, folder) = (newName ?? old.displayName, folder ?? day)
        let writer = try writer
        try writer.markMediaItemsMissing(ids: [itemID])
        try save(number, as: name, in: folder, isProvisional: true)
        let found = try #require(try ids(in: folder).map { try item($0) }.first { $0.displayName == name })
        let adoption = RenameMoveAdoption(
            item: try MediaItem(
                id: old.id, volumeID: old.volumeID, folderID: found.folderID, kind: found.kind,
                path: found.path, metadata: found.metadata, fileSize: found.fileSize,
                modifiedAt: found.modifiedAt, dateAdded: old.dateAdded,
                contentFingerprint: found.contentFingerprint),
            removeProvisionalID: found.id)
        return (found.id, {
            _ = try? writer.applyRenameMoveAdoptions(markingMissingIDs: [], adoptions: [adoption])
        })
    }

    /// Selects a photo of Trip and waits until the window shows it. Then another one
    /// takes its place, and moves to Day before the window shows that. The item isn't
    /// labeled, so it stands for the other photo and follows it. Returns the item.
    func selectPhotoThatIsReplacedAndMoved() async throws -> Int64 {
        let selected = try #require(ids(in: trip).first)
        let name = try item(selected).displayName
        try save(1, as: name, in: trip)
        await model.refreshLibrary()
        model.selectItem(selected)
        model.loadItemsIfNeeded(ids: [selected])
        await waitUntil { self.model.selectedItem?.fileSize == 1 }
        try save(2, as: name, in: trip)
        try prepareMatch(of: selected, showing: 2).match()
        #expect(try item(selected).folderID == day.id)
        #expect(try item(selected).fileSize == 2)
        return selected
    }

    /// From now on, the window can't find out what became of the selected photo until
    /// `releaseReads`.
    ///
    /// After a refused change, it reads the photo in two ways at the same time: with a refresh, and
    /// on its own, because the photo is the active one. So with only the refresh held up, it is
    /// chance whether the photo is still selected when the test goes on.
    ///
    /// - Returns: Where the window waits once it reads the photo on its own.
    func holdReadsOfSelectedPhoto() async -> ReadGate {
        // Otherwise a read that is still running could be the one that waits.
        await waitUntil { [model] in
            model.queuedItemLoadIDs.isEmpty && model.pendingItemLoads.isEmpty
                && model.browserStatePendingKeyFetches.isEmpty
        }
        let gate = ReadGate()
        readGates.append(gate)
        items.afterNextItemsRead { gate.pass() }
        catalog.hold(refreshes: true)
        return gate
    }

    /// Lets everything go on that waits in the catalog.
    func releaseReads() {
        catalog.release()
        readGates.forEach { $0.release() }
    }
}
