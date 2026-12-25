// Covers what I give to twins that changed places unnoticed, in
// features/labeling/labels-and-moves.feature (decision 0017, section 8). `TwinCasesTests` has
// where labels end up in all cases that the reviews of #513 compared.
import Synchronization
import Testing
import ChidoriDomain
@testable import ChidoriServices
@testable import ChidoriPersistence

/// Two photos with fingerprints that changed places. A check noticed nothing, because nobody
/// had given them anything.
private func swappedTwins(isOneFolder: Bool = false) async throws -> (TwinLibrary, TwinUser) {
    let twins = try await TwinLibrary("ab", labels: [:], isOneFolder: isOneFolder)
    twins.rearrange("ab ba")
    try await twins.library.rescanAll()
    return (twins, TwinUser(twins.library))
}

private enum BeforeTheRead: CaseIterable {
    case nothing, folderIsOpened, everythingIsIndexed, everythingIsChecked
}

/// The large photo shows the file, so the user means that one, whatever the catalog has there.
/// The item takes that photo and keeps its ID, also if a check comes first.
@Test(arguments: ["red", "Rome"], BeforeTheRead.allCases)
private func theFirstThingIGiveIsForTheFileInThatPlace(mark: String, before: BeforeTheRead) async throws {
    let (twins, user) = try await swappedTwins()
    let library = twins.library
    let id = try library.item(twins.path("a")).id
    try await user.mark(twins.path("a"), mark)
    switch before {
    case .nothing: break
    case .folderIsOpened: _ = try await library.rescan("Library/a", policy: .folderOpen)
    case .everythingIsIndexed: try await library.indexEverything()
    case .everythingIsChecked: try await library.rescanAll()
    }
    await user.read()

    #expect(try library.item(twins.path("a")).id == id)
    #expect(try library.item(twins.path("a")).contentFingerprint == fingerprint("b", size: 200))
    for _ in 1...2 {
        try await library.rescanAll()
        #expect(try library.marks(ofPhoto: "b") == [mark])
        #expect(try library.marks(ofPhoto: "a").isEmpty)
        #expect(try library.missingPaths().isEmpty)
    }

    // From now on it follows that photo.
    twins.rearrange("ab ba")
    try await library.rescanAll()
    #expect(try library.marks(ofPhoto: "b") == [mark])
    #expect(try library.item(twins.path("b")).id == id)
}

/// The second one comes before the file was read, or while it is read.
@Test(arguments: [true, false])
func severalThingsGivenQuicklyAreAllForThatFile(whileItIsRead: Bool) async throws {
    let (twins, user) = try await swappedTwins()
    let library = twins.library
    let path = twins.path("a")
    try await user.label(path, .red)
    if whileItIsRead {
        let isFirst = Mutex(true)
        library.nas.setAfterReading { read in
            guard read == path, isFirst.withLock({ defer { $0 = false }; return $0 }) else { return }
            // Without a step for undo, because this can't wait.
            #expect(throws: Never.self) {
                try library.give("Rome", to: library.present(path))
                try library.label(path, .green)
            }
        }
    } else {
        try await user.give("Rome", path)
        try await user.label(path, .green)
    }
    await user.read()
    library.nas.setAfterReading(nil)
    for _ in 1...2 { try await library.rescanAll() }
    #expect(try library.marks(ofPhoto: "b") == ["green", "Rome"])
    #expect(try library.marks(ofPhoto: "a").isEmpty)
}

/// Undo brought back what the first photo had, before the file was read. The item doesn't take
/// the other photo then, and the next check brings the label to the first one.
@Test func whatUndoBringsBackBeforeTheReadStaysWithItsPhoto() async throws {
    let twins = try await TwinLibrary("ab", labels: [:])
    let user = TwinUser(twins.library)
    let library = twins.library
    let path = twins.path("a")
    try await user.label(path, .red)
    await user.read()
    try await user.label(path, nil)
    twins.rearrange("ab ba")
    try await user.label(path, .green)
    for _ in 1...2 { #expect(try await user.undo() == 0) }
    await user.read()
    #expect(try library.item(path).contentFingerprint == fingerprint("a", size: 200))
    try await library.rescanAll()
    #expect(try library.marks(ofPhoto: "a") == ["red"])
    #expect(try library.marks(ofPhoto: "b").isEmpty)
}

/// The catalog had the photo in b's place, too, until a took it. That one has a keyword, so it
/// keeps its fingerprint. If the two change places again right then, a check still notices.
@Test func aCheckNoticesThatTwinsChangedPlacesAgain() async throws {
    let twins = try await TwinLibrary("ab", labels: [:])
    let user = TwinUser(twins.library)
    let library = twins.library
    try await user.give("Rome", twins.path("b"))
    await user.read()
    twins.rearrange("ab ba")
    try await user.label(twins.path("a"), .red)
    await user.read()
    twins.rearrange("ab ba")
    for _ in 1...2 {
        try await library.rescanAll()
        #expect(try library.marks(ofPhoto: "b") == ["red", "Rome"])
        #expect(try library.marks(ofPhoto: "a").isEmpty)
        #expect(try library.missingPaths().isEmpty)
    }
}

/// The NAS is gone when the photos should be read. From then on they are ordinary labeled ones, as
/// after quitting (`AcceptedTwinCase.notReadInTime`).
@Test func losingTheNASEndsTheWaitForTheRead() async throws {
    let (twins, user) = try await swappedTwins()
    let library = twins.library
    try await user.label(twins.path("a"), .red)
    try await user.label(twins.path("b"), .green)
    library.nas.setMounted(false)
    await user.read()
    library.nas.setMounted(true)
    let ids = try "ab".map { try library.item(twins.path($0)).id }
    #expect(try library.catalog.database.itemIDsWithDueRead(among: ids).isEmpty)
    try await library.rescanAll()
    #expect(try library.marks(ofPhoto: "a") == ["red"])
    #expect(try library.marks(ofPhoto: "b") == ["green"])
}

/// The catalog had both photos in each other's places, so both thumbnails are wrong. Nothing in
/// their keys changes.
@Test func thePicturesOfBothPlacesAreMadeAnew() async throws {
    let (twins, _) = try await swappedTwins()
    let library = twins.library
    let forgotten = Mutex<Set<String>>([])
    let indexer = makeIndexer(
        catalog: library.catalog, fileSystem: library.nas, decoder: library.nas, connection: library.nas,
        contentHasher: library.nas, clock: library.clock,
        forgetPictures: { item in forgotten.withLock { _ = $0.insert(item.path.displayPath) } }
    )
    try library.label(twins.path("a"))
    await indexer.readFingerprints(ofItems: [try library.item(twins.path("a")).id])
    await indexer.waitForFingerprints()
    #expect(forgotten.withLock { $0 } == [twins.path("a"), twins.path("b")])
}

// MARK: - What is read

/// Only the first label or keyword of a photo with a twin or a copy has it read once more, and
/// nothing is written about it if it is still the same.
@Test func onlyTheFirstThingIGiveToATwinHasItReadOnceMore() async throws {
    let twins = try await TwinLibrary("ab", labels: [:])
    let library = twins.library
    library.nas.addFile("Library/One/alone.jpg", size: 300, modified: 5_000, content: "d")
    library.nas.addFile("Library/One/original.jpg", size: 400, modified: 5_000, content: "e")
    library.nas.addFile("Library/One/copy.jpg", size: 400, modified: 5_000, content: "e")
    try await library.rescanAll()
    let user = TwinUser(library)
    twins.recordReads()
    library.nas.setBeforeMetadata { Issue.record("read the metadata of \($0)") }
    try await user.label("Library/One/alone.jpg", .red)
    await user.read()
    #expect(twins.reads.takeAll().isEmpty)
    let alone = try library.item("Library/One/alone.jpg").id
    #expect(try library.catalog.database.itemIDsWithDueRead(among: [alone]).isEmpty)
    for path in ["Library/One/original.jpg", twins.path("a")] {
        let before = try library.item(path)
        try await user.label(path, .red)
        await user.read()
        #expect(twins.reads.takeAll() == [path])
        #expect(try library.item(path) == before.withColorLabel(.red))

        try await user.give("Rome", path)
        try await user.label(path, .green)
        await user.read()
        try await user.label(path, nil)
        await user.read()
        #expect(twins.reads.takeAll().isEmpty)
    }
}

/// Undo and redo give a photo back what it had, wherever that is by now.
@Test func undoAndRedoHaveNothingReadOnceMore() async throws {
    let twins = try await TwinLibrary("ab", labels: [:])
    let user = TwinUser(twins.library)
    try await user.label(twins.path("a"), .red)
    await user.read()
    _ = try await user.undo()
    twins.recordReads()
    _ = try await user.changes.redo()
    await user.read()
    #expect(twins.reads.takeAll().isEmpty)
    #expect(try twins.library.marks(ofPhoto: "a") == ["red"])
}
