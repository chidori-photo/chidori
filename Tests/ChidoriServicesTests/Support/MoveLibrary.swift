import Testing
import ChidoriDomain
import TestSupport
@testable import ChidoriServices
@testable import ChidoriPersistence

/// A library on a `FakeNAS`, indexed into a real catalog, in memory unless a test brings one.
struct MoveLibrary {
    let nas: FakeNAS
    let clock: FakeClock
    let catalog: TestCatalog
    let indexer: CatalogIndexer

    /// The same library after quitting and opening chidori (`TestCatalog.reopened`).
    func reopened(
        path: String? = nil, batchSize: Int = 200, reader: NASReader = NASReader()
    ) throws -> MoveLibrary {
        try MoveLibrary(
            catalog: catalog.reopened(path: path), nas: nas, clock: clock, batchSize: batchSize, reader: reader
        )
    }

    /// `hasher` reads the fingerprints instead of `nas`.
    init(
        catalog existing: TestCatalog? = nil,
        nas: FakeNAS = FakeNAS(),
        clock: FakeClock = FakeClock(),
        batchSize: Int = 200,
        hasher: (any ContentHasher)? = nil,
        reader: NASReader = NASReader()
    ) throws {
        self.nas = nas
        self.clock = clock
        catalog = try existing ?? makeCatalog()
        indexer = makeIndexer(
            catalog: catalog,
            fileSystem: nas,
            decoder: nas.decoder,
            connection: nas,
            batchSize: batchSize,
            contentHasher: hasher ?? nas,
            clock: clock,
            reader: reader
        )
        nas.addFolders("Library/Other")
        nas.addFile("Library/Other/known.jpg")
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

    func label(_ path: String, _ label: Label? = .red) throws {
        _ = try catalog.database.setMediaItemColorLabel(itemID: try item(path).id, label: label)
    }

    /// Labels items and reads their fingerprints, as the app does.
    func labelAndRead(_ paths: String...) async throws {
        for path in paths { try label(path) }
        await indexer.readFingerprints(ofItems: try paths.map { try item($0).id })
        await indexer.waitForFingerprints()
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

let inbox = "Library/Inbox/IMG_0001.JPG"
let archive = "Library/Archive/IMG_0001.JPG"

/// A library whose photo `inbox`, with the content "a", is red, and hashed
/// unless `isHashed` is false.
func makeLabeledInbox(isHashed: Bool = true) async throws -> MoveLibrary {
    let library = try MoveLibrary()
    library.nas.addFolders("Library/Inbox", "Library/Archive", "Library/Third")
    library.nas.addPhoto(inbox, "a")
    try await library.indexEverything()
    if isHashed {
        try await library.rescanAll()
    }
    if isHashed {
        try await library.labelAndRead(inbox)
    } else {
        try library.label(inbox, .red)
    }
    return library
}

extension FakeNAS {
    /// Puts a photo there whose size, times and capture date follow from its
    /// content, so that a copy or a moved file is the same in every detail.
    func addPhoto(_ path: String, _ content: Character) {
        let number = Int64(content.asciiValue ?? 0)
        addFile(path, size: 100 + number, modified: number * 1_000, content: content)
        setCaptureDate(number, of: path)
    }
}

extension MoveLibrary {
    /// Another indexer for the same library that reads the catalog through `store`.
    func indexer(reading store: CountingStore, batchSize: Int = 200) -> CatalogIndexer {
        makeIndexer(
            catalog: catalog,
            fileSystem: nas,
            decoder: nas.decoder,
            connection: nas,
            batchSize: batchSize,
            contentHasher: nas,
            clock: clock,
            store: store
        )
    }

    /// The labels of all items at a path, missing ones included.
    func labels(_ path: String) throws -> [Label?] {
        try items(path).map(\.colorLabel)
    }
}
