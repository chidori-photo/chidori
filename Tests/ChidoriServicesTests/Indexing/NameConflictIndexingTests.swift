// Covers index jobs and rescans in features/indexing/name-conflicts.feature.
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriPersistence

private func bytes(_ text: String?) -> [UInt8]? {
    text.map { Array($0.utf8) }
}

/// The two ways chidori notices what changed on the NAS.
enum FolderCheck: CaseIterable, Sendable {
    case indexJob
    case rescan
}

/// What must be the same however a change was noticed.
private struct Entry: Equatable {
    let id: Int64
    let path: String
    let otherName: String?
    let label: Label?
    var size: Int64 = 0
    var dateAdded: Int64 = 0
    var randomKey: RandomKey?
}

private struct Library {
    let catalog: TestCatalog
    let fileSystem = TestFileSystem()
    let decoder = TestDecoder()
    let indexer: CatalogIndexer
    var database: CatalogDatabase { catalog.database }

    init() throws {
        catalog = try makeCatalog()
        indexer = makeIndexer(catalog: catalog, fileSystem: fileSystem, decoder: decoder, batchSize: 2)
    }

    /// Lists `entries` in the folder at `path`, below the root folder.
    func set(_ path: String, _ entries: [FileEntry]) {
        fileSystem.set(absolute(path), entries)
    }

    func indexEverything() async throws {
        _ = try queueEverything(catalog)
        _ = try await indexer.runNextJob()
    }

    func run(_ check: FolderCheck) async throws {
        switch check {
        case .indexJob:
            try await indexEverything()
        case .rescan:
            // Parents have lower IDs than their subfolders here.
            for folder in try database.folders() where folder.indexState == .indexed {
                _ = try await indexer.rescanFolder(folder.id, policy: .scheduled)
            }
        }
    }

    func folder(_ path: String) throws -> Folder {
        try #require(try database.folders().first { $0.path.displayPath == path })
    }

    func items() throws -> [MediaItem] {
        try database.folders().flatMap { try database.mediaItems(inFolder: $0.id) }
    }

    func entries() throws -> [Entry] {
        try database.folders().map {
            Entry(id: $0.id, path: $0.path.displayPath, otherName: $0.otherName, label: $0.colorLabel)
        } + items().map {
            Entry(
                id: $0.id, path: $0.path.displayPath, otherName: $0.otherName, label: $0.colorLabel,
                size: $0.fileSize, dateAdded: $0.dateAdded, randomKey: $0.randomKey
            )
        }
    }
}

struct NameConflictIndexingTests {
    // MARK: - Two names in one listing

    /// On the real share both names open the same folder. Here they differ, so
    /// that the test sees which one was opened.
    @Test func pairOfFoldersIsIndexedOnceAndTheJobContinues() async throws {
        let library = try Library()
        library.set("Library", [directory("trip"), directory("Trip"), directory("Zoo")])
        library.set("Library/Trip", [directory("Day 1"), file("a.jpg")])
        library.set("Library/trip", [directory("Day 1"), directory("Day 2"), file("a.jpg")])
        library.set("Library/Trip/Day 1", [file("b.jpg")])
        library.set("Library/trip/Day 1", [file("b.jpg")])
        library.set("Library/Zoo", [file("c.jpg")])

        try await library.indexEverything()

        #expect(try library.database.activeIndexJob() == nil)
        #expect(try library.database.failedFolders().isEmpty)
        #expect(try library.database.folders().map(\.path.displayPath) == [
            "Library", "Library/Trip", "Library/Zoo", "Library/Trip/Day 1",
        ])
        #expect(try library.database.folders().allSatisfy { $0.indexState == .indexed })
        #expect(try library.items().map(\.path.displayPath) == [
            "Library/Trip/a.jpg", "Library/Zoo/c.jpg", "Library/Trip/Day 1/b.jpg",
        ])
        #expect(!library.fileSystem.listedPaths.contains { $0.contains("Library/trip") })
        #expect(try library.database.nameConflicts() == [
            NameConflict(kind: .folder, path: try RelativePath("Library/Trip"), otherName: "trip"),
        ])
    }

    @Test(arguments: FolderCheck.allCases, [
        ["IMG.jpg", "img.jpg"],
        ["Cafe\u{0301}.jpg", "Caf\u{00E9}.jpg"],
        ["Strasse.jpg", "Stra\u{00DF}e.jpg"],
        ["file.jpg", "\u{FB01}le.jpg"],
        ["IMG.JPG", "IMG.jpg", "img.jpg"],
    ])
    func pairOfFilesIsListedOnce(check: FolderCheck, names: [String]) async throws {
        let library = try Library()
        library.set("Library", [file("other.jpg")])
        try await library.indexEverything()

        library.set("Library", names.reversed().map { file($0) } + [file("other.jpg")])
        try await library.run(check)
        try await library.run(check)

        let items = try library.items().filter { $0.displayName != "other.jpg" }
        #expect(items.count == 1)
        #expect(bytes(items.first?.displayName) == bytes(names[0]))
        #expect(bytes(items.first?.otherName) == bytes(names[1]))
        #expect(try library.folder("Library").indexState == .indexed)
        #expect(try library.database.nameConflicts().count == 1)
    }

    @Test(arguments: FolderCheck.allCases)
    func knownNamesStayWhenASecondOneAppears(check: FolderCheck) async throws {
        let library = try Library()
        library.set("Library", [directory("trip"), file("img.jpg")])
        try await library.indexEverything()

        library.set("Library", [
            directory("Trip"), directory("trip"), file("IMG.jpg", size: 999), file("img.jpg"),
        ])
        try await library.run(check)

        #expect(try library.folder("Library/trip").otherName == "Trip")
        let item = try #require(try library.items().first)
        #expect(item.displayName == "img.jpg")
        #expect(item.otherName == "IMG.jpg")
        #expect(item.fileSize == 100)
        #expect(try library.items().count == 1)
    }

    enum Fix: CaseIterable, Sendable {
        case secondNameGone
        case firstNameGone
        case bothGone
    }

    @Test(arguments: FolderCheck.allCases, Fix.allCases)
    func fixedPairIsNoLongerShown(check: FolderCheck, fix: Fix) async throws {
        let library = try Library()
        library.set("Library", [
            directory("Trip"), directory("trip"), file("IMG.jpg"), file("img.jpg"),
        ])
        try await library.indexEverything()
        #expect(try library.database.nameConflicts().count == 2)

        switch fix {
        case .secondNameGone: library.set("Library", [directory("Trip"), file("IMG.jpg")])
        case .firstNameGone: library.set("Library", [directory("trip"), file("img.jpg")])
        case .bothGone: library.set("Library", [])
        }
        try await library.run(check)

        #expect(try library.database.nameConflicts().isEmpty)
        #expect(try library.items().count == 1)
        #expect(try library.database.folders().count == 2)
        if fix == .firstNameGone {
            #expect(try library.items().first?.displayName == "img.jpg")
            #expect(try library.database.folders().last?.displayName == "trip")
        }
    }

    // MARK: - One name in a new spelling

    /// Renames a folder at the top, one inside it and a file, and changes
    /// another file whose name changed as well.
    private func rename(in library: Library) {
        library.set("Library", [directory("TRIPS"), file("top.JPG")])
        library.set("Library/TRIPS", [directory("DAY"), file("a.jpg"), file("B.jpg", size: 777)])
        library.set("Library/TRIPS/DAY", [file("c.jpg"), file("Cafe\u{0301}.jpg")])
    }

    private func makeIndexedLibrary() async throws -> Library {
        let library = try Library()
        library.set("Library", [directory("Trips"), file("top.jpg")])
        library.set("Library/Trips", [directory("Day"), file("a.jpg"), file("b.jpg")])
        library.set("Library/Trips/Day", [file("c.jpg"), file("Caf\u{00E9}.jpg")])
        try await library.indexEverything()
        let ids = try library.items().map(\.id)
        _ = try library.database.setMediaItemColorLabels(ids: ids, label: .purple)
        for folder in try library.database.folders() {
            _ = try library.database.setFolderColorLabel(folderID: folder.id, label: .yellow)
        }
        return library
    }

    @Test(arguments: FolderCheck.allCases)
    func newSpellingsKeepEverythingTheUserAdded(check: FolderCheck) async throws {
        let library = try await makeIndexedLibrary()
        let before = try library.entries()

        rename(in: library)
        try await library.run(check)

        let after = try library.entries()
        #expect(after.map(\.path) == [
            "Library", "Library/TRIPS", "Library/TRIPS/DAY",
            "Library/top.JPG",
            "Library/TRIPS/a.jpg", "Library/TRIPS/B.jpg",
            "Library/TRIPS/DAY/Cafe\u{0301}.jpg", "Library/TRIPS/DAY/c.jpg",
        ])
        #expect(after.map(\.id) == before.map(\.id))
        #expect(after.map(\.label) == before.map(\.label))
        #expect(after.map(\.dateAdded) == before.map(\.dateAdded))
        #expect(after.map(\.randomKey) == before.map(\.randomKey))
        #expect(after.first { $0.path.hasSuffix("B.jpg") }?.size == 777)
        let cafe = try #require(after.first { $0.path.hasSuffix("Caf\u{00E9}.jpg") })
        #expect(bytes(cafe.path) == bytes("Library/TRIPS/DAY/Cafe\u{0301}.jpg"))
        #expect(try library.items().allSatisfy { !$0.isMissing })
        #expect(try library.database.folders().allSatisfy { $0.indexState == .indexed })
        #expect(try library.database.nameConflicts().isEmpty)
        #expect(!library.fileSystem.listedPaths.suffix(3).contains { $0.contains("Trips") })
    }

    @Test func indexJobAndRescanGiveTheSameResult() async throws {
        let indexed = try await makeIndexedLibrary()
        let rescanned = try await makeIndexedLibrary()
        for library in [indexed, rescanned] {
            rename(in: library)
            library.set("Library/TRIPS/DAY", [
                file("C.JPG"), file("c.jpg"), file("Cafe\u{0301}.jpg"), file("Caf\u{00E9}.jpg"),
            ])
        }

        try await indexed.run(.indexJob)
        try await rescanned.run(.rescan)

        #expect(try indexed.entries() == rescanned.entries())
        #expect(try indexed.database.nameConflicts() == rescanned.database.nameConflicts())
        #expect(try indexed.database.nameConflicts().count == 2)
        #expect(try indexed.items().map(\.metadata) == rescanned.items().map(\.metadata))
    }

    @Test func rescanReadsAFileInANewSpellingOnlyIfItChanged() async throws {
        let library = try await makeIndexedLibrary()
        library.set("Library/Trips", [directory("Day"), file("A.jpg"), file("B.jpg", size: 777)])
        let folder = try library.folder("Library/Trips")
        let readBefore = library.decoder.photoCallPaths.count

        let report = try await library.indexer.rescanFolder(folder.id)

        #expect(library.decoder.photoCallPaths.dropFirst(readBefore)
            == [absolute("Library/Trips/B.jpg")])
        #expect(report.updatedItemCount == 2)
        #expect(report.itemsChanged)
        #expect(!report.subfoldersChanged)
        #expect(try await !library.indexer.rescanFolder(folder.id).itemsChanged)
    }

    @Test(arguments: [["DAY"], ["Day", "day"]])
    func rescanReportsAFolderInANewSpelling(names: [String]) async throws {
        let library = try await makeIndexedLibrary()
        let files = [file("a.jpg"), file("b.jpg")]
        library.set("Library/Trips", names.map { directory($0) } + files)
        let folder = try library.folder("Library/Trips")

        let report = try await library.indexer.rescanFolder(folder.id)

        #expect(report.subfoldersChanged)
        #expect(report.addedSubfolderCount == 0)
        #expect(!report.itemsChanged)
        #expect(try await !library.indexer.rescanFolder(folder.id).subfoldersChanged)

        library.set("Library/Trips", files)
        let last = try await library.indexer.rescanFolder(folder.id)
        #expect(last.updatedSubfolderCount == names.count - 1)
    }

    /// The missing item takes the place of a provisional one, whose name got a
    /// new spelling since it was found.
    @Test func moveIsRecognizedWhenTheNewNameChangedItsSpelling() async throws {
        let catalog = try makeRescanCatalog()
        let fingerprint = try fingerprint("e")
        try catalog.database.upsertMediaItems([
            makeRescanDraft(
                catalog: catalog, path: "Library/2024/old.jpg", randomKey: 1,
                contentFingerprint: fingerprint
            ),
        ])
        let old = try #require(try catalog.database.mediaItems(inFolder: catalog.folder.id).first)
        let fileSystem = RescanFileSystem()
        let indexer = makeRescanIndexer(
            catalog: catalog,
            fileSystem: fileSystem,
            decoder: RescanDecoder(),
            hasher: RescanHasher(outcomes: [
                rescanAbsolute("Library/2024/NEW.jpg"): .success(fingerprint),
            ])
        )
        fileSystem.set(rescanAbsolute("Library/2024"), [regularEntry("new.jpg")])
        _ = try await indexer.rescanFolder(catalog.folder.id, policy: .folderOpen)

        fileSystem.set(
            rescanAbsolute("Library/2024"),
            [regularEntry("NEW.jpg"), regularEntry("New.jpg")]
        )
        let report = try await indexer.rescanFolder(catalog.folder.id, policy: .scheduled)

        #expect(report.adoptedRenameMoveCount == 1)
        let items = try catalog.database.mediaItems(inFolder: catalog.folder.id)
        #expect(items.map(\.id) == [old.id])
        #expect(items.map(\.displayName) == ["NEW.jpg"])
        #expect(items.map(\.otherName) == ["New.jpg"])
    }
}
