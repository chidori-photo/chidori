import Synchronization
import Testing
import ChidoriDomain
import TestSupport
@testable import ChidoriServices
@testable import ChidoriPersistence

/// The files that were read for a fingerprint. A class, because the NAS and the test share it.
final class ReadLog: Sendable {
    private let log = Mutex<[String]>([])

    var paths: [String] { log.withLock { $0 } }

    func add(_ path: String) { log.withLock { $0.append(path) } }

    func takeAll() -> [String] {
        log.withLock { paths in
            defer { paths = [] }
            return paths
        }
    }
}

/// Photos with one size and one modification time, named after their contents.
///
/// `labels` says which ones the user labeled. Those without a label have no fingerprint yet
/// if `areHashed` is false, as most photos after a first index.
struct TwinLibrary {
    /// Whether all photos are in one folder, or each in one of its own.
    let isOneFolder: Bool
    let library: MoveLibrary
    let labels: [Character: Label]
    let ids: [Character: Int64]
    /// The files that were read for a fingerprint since the library was ready.
    let reads = ReadLog()

    init(
        _ letters: String = "abc", labels: [Character: Label], isOneFolder: Bool = false, areHashed: Bool = true,
        catalog: TestCatalog? = nil
    ) async throws {
        self.isOneFolder = isOneFolder
        self.labels = labels
        // The closures below can't use `self` before all of its properties are set.
        let library = try MoveLibrary(catalog: catalog)
        self.library = library
        library.nas.addFolders("Library/One")
        for letter in letters + "n" { library.nas.addFolders("Library/\(letter)") }
        for letter in letters { library.nas.addTwin(Self.path(letter, isOneFolder), letter) }
        try await library.indexEverything()
        if areHashed { try await library.rescanAll() }
        for (letter, label) in labels { try library.label(Self.path(letter, isOneFolder), label) }
        let paths = labels.keys.map { Self.path($0, isOneFolder) }
        await library.indexer.readFingerprints(ofItems: try paths.map { try library.item($0).id })
        await library.indexer.waitForFingerprints()
        ids = try Dictionary(uniqueKeysWithValues: letters.map { letter in
            (letter, try library.item(Self.path(letter, isOneFolder)).id)
        })
    }

    /// The same library after quitting and opening chidori with its catalog at `path`.
    init(_ old: TwinLibrary, reopenedFrom path: String) throws {
        (isOneFolder, labels, ids) = (old.isOneFolder, old.labels, old.ids)
        library = try old.library.reopened(path: path)
    }

    private static func path(_ letter: Character, _ isOneFolder: Bool) -> String {
        isOneFolder ? "Library/One/\(letter).jpg" : "Library/\(letter)/photo.jpg"
    }

    func path(_ letter: Character) -> String { Self.path(letter, isOneFolder) }

    /// Moves photos all at once: "ab ba" swaps two of them.
    func rearrange(_ moves: String) {
        let moves = moves.split(separator: " ").map { (from: $0.first!, to: $0.last!) }
        for move in moves { library.nas.move(path(move.from), to: "Library/moving-\(move.from)") }
        for move in moves { library.nas.move("Library/moving-\(move.from)", to: path(move.to)) }
    }

    func recordReads() {
        library.nas.setBeforeHash { [reads] path in reads.add(path) }
    }

    /// The labels of what is present at a place.
    func presentLabels(_ letter: Character) throws -> [Label?] {
        try library.items(path(letter)).filter { !$0.isMissing }.map(\.colorLabel)
    }

    /// Checks that every label is on its photo, wherever that is, and that no item stands
    /// for another photo than the file in its place.
    func expectLabelsOnTheirPhotos(_ comment: Comment, sourceLocation: SourceLocation = #_sourceLocation) throws {
        let present = try library.allItems().filter { !$0.isMissing && $0.fileSize == 200 }
        for item in present {
            let content = try #require(library.nas.content(item.path.displayPath), comment, sourceLocation: sourceLocation)
            #expect(item.colorLabel == labels[content], comment, sourceLocation: sourceLocation)
            if labels[content] != nil {
                #expect(item.id == ids[content], comment, sourceLocation: sourceLocation)
            }
            #expect(item.contentFingerprint == (try fingerprint(content, size: 200)), comment, sourceLocation: sourceLocation)
        }
        #expect(present.allSatisfy { !$0.isProvisional }, comment, sourceLocation: sourceLocation)
    }
}

extension FakeNAS {
    func addTwin(_ path: String, _ content: Character, modified: Int64 = 5_000) {
        addFile(path, size: 200, modified: modified, content: content)
    }
}

/// Its pictures show what the file has when they are made.
func makeThumbnails(_ nas: FakeNAS) throws -> ThumbnailService {
    @Sendable func name(_ path: String) -> String { String(path.dropFirst(testMountPath.count + 1)) }
    return ThumbnailService(
        generator: TestGenerator { path, _ in
            jpeg(tag: nas.content(name(path))?.asciiValue ?? 0)
        } openedFile: { nas.seenFile(name($0)) },
        fileSystem: nas,
        fileStore: TestFileStore(),
        cacheIndex: TestCacheIndex(),
        clock: FakeClock(),
        budget: try budget(high: 1_000_000, low: 500_000)
    )
}

/// The user in front of the window, which is up to date. What they give to photos can be
/// undone, and has the photos read as in the app, but only once a test calls `read`.
final class TwinUser: Sendable {
    let library: MoveLibrary
    let changes: UndoableChanges
    private let takeIDs: @Sendable () -> [Int64]

    init(_ library: MoveLibrary) {
        // `Mutex` can't be copied, so the closure keeps this box instead of the user.
        final class Box: Sendable { let ids = Mutex<[Int64]>([]) }
        let box = Box()
        self.library = library
        changes = UndoableChanges(
            keywords: library.catalog.database, writer: library.catalog.database, eventLog: nil,
            newlyAnnotated: { ids in box.ids.withLock { $0 += ids } }
        )
        takeIDs = { box.ids.withLock { ids in defer { ids = [] }; return ids } }
    }

    func label(_ path: String, _ label: Label?) async throws {
        _ = try await changes.setColorLabels([library.present(path)], label: label)
    }

    func give(_ keyword: String, _ path: String) async throws {
        _ = try await changes.addKeywords(library.keywords.choices(typed: keyword), to: [library.present(path)])
    }

    /// Gives a photo `mark`, which is a label or the name of a keyword.
    func mark(_ path: String, _ mark: String) async throws {
        if let label = Label(rawValue: mark) { try await self.label(path, label) } else { try await give(mark, path) }
    }

    /// Returns how many photos were left out.
    func undo() async throws -> Int { try #require(try await changes.undo()).undone.leftOutCount }

    /// What the app does right after each change.
    func read() async {
        await library.indexer.readFingerprints(ofItems: takeIDs())
        await library.indexer.waitForFingerprints()
    }
}

extension MoveLibrary {
    private func marks(_ items: [MediaItem]) throws -> Set<String> {
        try items.reduce(into: []) { marks, item in
            marks.formUnion(try names(item))
            if let label = item.colorLabel { marks.insert(label.rawValue) }
        }
    }

    /// The label and the names of the keywords of the item in the place where the photo with
    /// this content is.
    func marks(ofPhoto content: Character) throws -> Set<String> {
        try marks(allItems().filter { !$0.isMissing && nas.content($0.path.displayPath) == content })
    }

    func marksOfMissingPhotos() throws -> Set<String> { try marks(allItems().filter(\.isMissing)) }
}
