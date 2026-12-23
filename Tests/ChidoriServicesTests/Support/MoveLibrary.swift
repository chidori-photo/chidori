import Testing
import ChidoriDomain
@testable import ChidoriServices
@testable import ChidoriPersistence

/// A library on a `FakeNAS`, indexed into a real catalog in memory.
struct MoveLibrary {
    let nas = FakeNAS()
    let clock = AdjustableClock()
    let catalog: TestCatalog
    let indexer: CatalogIndexer

    init(batchSize: Int = 200) throws {
        catalog = try makeCatalog()
        indexer = Self.makeIndexer(nas, clock, catalog, batchSize: batchSize)
        nas.addFolders("Library/Other")
        nas.addFile("Library/Other/known.jpg")
    }

    private static func makeIndexer(
        _ nas: FakeNAS,
        _ clock: AdjustableClock,
        _ catalog: TestCatalog,
        batchSize: Int = 200,
        hashingLimit: Int = 50_000
    ) -> CatalogIndexer {
        ChidoriServicesTests.makeIndexer(
            catalog: catalog,
            fileSystem: nas,
            decoder: nas,
            connection: nas,
            batchSize: batchSize,
            contentHasher: nas,
            clock: clock,
            reader: NASReader(maxReads: 1),
            rescanHashingLimit: hashingLimit
        )
    }

    /// The same library after a restart, with another limit for one pass.
    func indexer(hashingLimit: Int) -> CatalogIndexer {
        Self.makeIndexer(nas, clock, catalog, hashingLimit: hashingLimit)
    }

    func indexEverything() async throws {
        _ = try queueEverything(catalog)
        _ = try await indexer.runNextJob()
    }

    func rescanAll() async throws {
        try await indexer.rescanScheduledFolders()
    }

    func rescan(_ path: String, policy: RescanPolicy = .scheduled) async throws -> RescanReport {
        let folder = try folder(path)
        return try await indexer.rescanFolder(folder.id, policy: policy)
    }

    func folder(_ path: String) throws -> Folder {
        try #require(try catalog.database.folders().first { $0.path.displayPath == path })
    }

    func allItems() throws -> [MediaItem] {
        try catalog.database.folders().flatMap { try catalog.database.mediaItems(inFolder: $0.id) }
    }

    func items(_ path: String) throws -> [MediaItem] {
        try allItems().filter { $0.path.displayPath == path }
    }

    func item(_ path: String) throws -> MediaItem {
        let found = try items(path)
        #expect(found.count == 1)
        return try #require(found.first)
    }

    func label(_ path: String, _ label: Label = .red) throws {
        _ = try catalog.database.setMediaItemColorLabel(itemID: try item(path).id, label: label)
    }

    func presentPaths(_ folderPath: String) throws -> [String] {
        try catalog.database.folders()
            .filter { $0.path.displayPath == folderPath }
            .flatMap { try catalog.database.mediaItems(inFolder: $0.id) }
            .filter { !$0.isMissing }
            .map { String($0.path.displayPath.dropFirst(folderPath.count + 1)) }
            .sorted()
    }

    func missingPaths() throws -> [String] {
        try allItems().filter(\.isMissing).map(\.path.displayPath).sorted()
    }
}
