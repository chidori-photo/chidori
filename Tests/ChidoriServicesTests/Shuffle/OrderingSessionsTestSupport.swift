import Foundation
import Testing
import ChidoriDomain
import TestSupport
@testable import ChidoriServices
@testable import ChidoriPersistence

/// The real catalog, but each read of a population waits until the test releases
/// it. By then it has read the catalog, so later changes aren't in its result.
final class GatedShuffleCatalog: ShuffleCatalog {
    let gate = StalledReads()
    private let base: CatalogDatabase
    private let threads = LockedList<Bool>()

    init(base: CatalogDatabase) {
        self.base = base
    }

    /// For each read, whether it ran on the main thread.
    var readsOnMainThread: [Bool] { threads.values }

    func shuffleInput(
        of population: Population,
        for configuration: ShuffleConfiguration,
        checkCancellation: @escaping @Sendable () throws -> Void
    ) async throws -> PopulationInput {
        noteThread()
        let read = try await base.shuffleInput(
            of: population, for: configuration, checkCancellation: checkCancellation)
        try gate.block()
        return read
    }

    func itemIDs(
        of population: Population,
        newerThan itemID: Int64?,
        checkCancellation: @escaping @Sendable () throws -> Void
    ) async throws -> PopulationItemIDs {
        noteThread()
        let read = try await base.itemIDs(
            of: population, newerThan: itemID, checkCancellation: checkCancellation)
        try gate.block()
        return read
    }

    func sortedItemIDs(
        of population: Population, by order: StoredSortOrder
    ) async throws -> PopulationItemIDs {
        noteThread()
        let read = try await base.sortedItemIDs(of: population, by: order)
        try gate.block()
        return read
    }

    /// Not `async`, because Swift doesn't let such a function ask for its thread.
    private func noteThread() {
        threads.append(Thread.isMainThread)
    }
}

final class LockedList<Element: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var elements: [Element] = []

    var values: [Element] { lock.withLock { elements } }
    func append(_ element: Element) { lock.withLock { elements.append(element) } }
}

/// A library with the folders Trip, Trip/Day and Other, and its ordering
/// sessions. New seeds are 1,000, 1,001 and so on.
///
/// Making another one with the same catalog is like a restart, after which the user can
/// enter the seed from before.
struct ShuffledLibrary {
    let catalog: CatalogDatabase
    let sessions: OrderingSessions
    let gated: GatedShuffleCatalog
    let trip: Folder
    let day: Folder
    let other: Folder

    /// - Parameters:
    ///   - seed: The one to begin with.
    ///   - isGated: Whether reads wait for `gated.gate`.
    ///   - orderIsComplete: Called when an order is complete, just before it counts.
    init(
        _ catalog: CatalogDatabase? = nil, seed: ShuffleSeed = ShuffleSeed(rawValue: 500),
        isGated: Bool = false, orderIsComplete: @escaping @Sendable () -> Void = {}
    ) throws {
        let catalog = try catalog ?? CatalogDatabase(path: ":memory:")
        self.catalog = catalog
        let root = try catalog.rootFolder() ?? catalog.addRootFolder(AddRootFolderCommand(
            volumeIdentity: try #require(VolumeIdentity(networkServer: "nas.local", share: "photos")),
            rootPath: try RelativePath("Library")))
        func folder(_ path: String, in parentID: Int64) throws -> Folder {
            try catalog.upsertFolder(
                volumeID: root.volumeID, parentID: parentID, path: try RelativePath(path), foundBy: .other)
        }
        trip = try folder("Library/Trip", in: root.id)
        day = try folder("Library/Trip/Day", in: trip.id)
        other = try folder("Library/Other", in: root.id)
        gated = GatedShuffleCatalog(base: catalog)
        let seeds = LockedList<Void>()
        sessions = OrderingSessions(
            catalog: isGated ? gated : catalog, seed: seed,
            makeSeed: {
                seeds.append(())
                return ShuffleSeed(rawValue: UInt64(999 + seeds.values.count))
            },
            orderIsComplete: orderIsComplete)
    }

    /// The app's seed, which counts for all folders.
    var seed: ShuffleSeed {
        get async { await sessions.seed }
    }

    var own: Population { Population(folderID: trip.id) }
    var whole: Population { Population(folderID: trip.id, includesSubfolders: true) }

    /// Adds photos to a folder as an index job does, and returns their IDs.
    @discardableResult
    func add(_ count: Int, to folder: Folder) throws -> [Int64] {
        let present = try catalog.mediaItems(inFolder: folder.id).map(\.id)
        try catalog.upsertMediaItems((0..<count).map { number in
            try MediaItemDraft(
                volumeID: folder.volumeID, folderID: folder.id, kind: .photo,
                path: try RelativePath("\(folder.path.displayPath)/\(present.count + number).jpg"),
                metadata: .photo(try PhotoMetadata()),
                fileSize: 1, modifiedAt: 1, dateAdded: 1,
                contentFingerprint: try ContentFingerprint(fileSize: 1, sha256: String(repeating: "a", count: 64)))
        })
        return try catalog.mediaItems(inFolder: folder.id).map(\.id).filter { !present.contains($0) }
    }

    /// Adds a photo, or gives the one with this name in the folder another date, as an
    /// index job or rescan does. Returns its ID.
    @discardableResult
    func put(
        _ name: String, in folder: Folder, captureDate: Int64? = nil,
        modifiedAt: Int64 = 1, dateAdded: Int64 = 1
    ) throws -> Int64 {
        let path = try RelativePath("\(folder.path.displayPath)/\(name)")
        try catalog.upsertMediaItems([
            try MediaItemDraft(
                volumeID: folder.volumeID, folderID: folder.id, kind: .photo, path: path,
                metadata: .photo(try PhotoMetadata(captureDate: captureDate)),
                fileSize: 1, modifiedAt: modifiedAt, dateAdded: dateAdded,
                contentFingerprint: try ContentFingerprint(fileSize: 1, sha256: String(repeating: "a", count: 64))),
        ])
        return try #require(try catalog.mediaItems(inFolder: folder.id).first { $0.path == path }).id
    }

    /// Moves a photo as a rescan does that finds a renamed file: it keeps its ID.
    func move(_ id: Int64, to folder: Folder) throws {
        let item = try #require(try catalog.mediaItems(ids: [id]).first)
        _ = try catalog.applyRenameMoveAdoptions(markingMissingIDs: [id], adoptions: [
            RenameMoveAdoption(item: try MediaItem(
                id: id, volumeID: item.volumeID, folderID: folder.id, kind: item.kind,
                path: try RelativePath("\(folder.path.displayPath)/moved \(id).jpg"),
                metadata: item.metadata, fileSize: item.fileSize,
                modifiedAt: item.modifiedAt, dateAdded: item.dateAdded,
                contentFingerprint: item.contentFingerprint)),
        ])
    }

    /// Returns once this many calls of `start` and `refresh` have begun. Each has
    /// then replaced or begun to wait for the one before.
    func waitForRequest(_ number: Int, file: String = #fileID, line: Int = #line) async throws {
        let deadline = ContinuousClock.now + hangLimit
        while await sessions.lastRequest < number {
            guard ContinuousClock.now < deadline else { throw WaitTimedOut(file: file, line: line) }
            try await Task.sleep(for: .milliseconds(1))
        }
    }

    /// The IDs in the order that the domain gives them.
    func sorted(_ population: Population, by order: StoredSortOrder) throws -> [Int64] {
        // Day is the only folder below Trip.
        let folders = [try #require(population.source.folderID)]
            + (population == whole ? [day.id] : [])
        return FolderSort.sorted(try folders.flatMap(catalog.mediaItems(inFolder:)), by: order).map(\.id)
    }

    /// The order that a new view of the catalog would show now.
    func freshOrder(
        _ population: Population, _ configuration: ShuffleConfiguration
    ) async throws -> [Int64] {
        try await ShuffledLibrary(catalog, seed: seed).sessions
            .start(population, configuration: configuration).itemIDs
    }
}

extension OrderingUpdate {
    var itemIDs: [Int64] { session.snapshot.itemIDs }
}
