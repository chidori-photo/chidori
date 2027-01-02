// Covers what I give to twins that changed places unnoticed, in
// features/labeling/labels-and-moves.feature (decision 0017, section 8). `TwinCasesTests` has
// where labels end up in all cases that the reviews of #513 compared.
// Also "A rename isn't forgotten if the check ends early" in features/indexing/missing-files-and-folders.feature.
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

/// The two changed places after chidori had read only one of them, so the catalog has the same photo in
/// both places. What I give to that one while it is missing is for the photo that chidori knows, whose
/// picture I see. Its twin looked like a copy, and got the label for good (#1080).
@Test(arguments: ReplacementCheck.allCases)
func aLabelForAMissingPhotoIsNotForItsTwin(check: ReplacementCheck) async throws {
    let twins = try await TwinLibrary("ab", labels: [:], areHashed: false)
    let (library, user) = (twins.library, TwinUser(twins.library))
    let place = twins.path("a")
    try await user.label(place, .red)
    await user.read()
    try await user.label(place, nil)
    twins.rearrange("ab ba")
    try await library.rescanAll()
    let known = try "ab".map { try library.item(twins.path($0)).contentFingerprint }
    #expect(try known == Array(repeating: fingerprint("a", size: 200), count: 2))

    library.nas.move(place, to: "Elsewhere")
    try await library.run(check, in: "Library/a")
    _ = try await user.changes.setColorLabels([library.item(place)], label: .green)
    library.nas.move("Elsewhere", to: place)
    try await library.run(check, in: "Library/a")

    for _ in 1...2 {
        #expect(try library.marks(ofPhoto: "b").isEmpty)
        #expect(try library.marksOfMissingPhotos() == ["green"])
        try await library.rescanAll()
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

/// The catalog refuses to save which photo is there. The user still means the one that they saw, so its file
/// is read and saved once more.
@Test func aSaveRefusedOnceStillLeavesTheLabelWithThePhotoISaw() async throws {
    let (twins, user) = try await swappedTwins()
    let library = twins.library
    let place = twins.path("a")
    let id = try library.item(place).id
    try await user.label(place, .red)
    library.catalog.writer.setMediaFailure(.storageFailure, times: 1)
    await user.read()
    #expect(try library.item(place).id == id)
    #expect(try library.item(place).contentFingerprint == fingerprint("b", size: 200))
    #expect(try library.catalog.database.itemIDsWithDueRead(among: [id]).isEmpty)
    for _ in 1...2 {
        try await library.rescanAll()
        #expect(try library.marks(ofPhoto: "b") == ["red"])
        #expect(try library.marks(ofPhoto: "a").isEmpty)
    }
}

/// It is tried twice and not for as long as the catalog refuses it. The photo is an ordinary labeled one
/// then, as if its file couldn't be read in time.
@Test(.timeLimit(.minutes(1)))
func aSaveRefusedTwiceEndsTheWaitForTheRead() async throws {
    let (twins, user) = try await swappedTwins()
    let library = twins.library
    let place = twins.path("a")
    let before = try library.item(place)
    try await user.label(place, .red)
    library.catalog.writer.setMediaFailure(.macFull)
    library.nas.setBeforeHash { [reads = twins.reads, writer = library.catalog.writer] path in
        reads.add(path)
        // Otherwise a mistake would have this test go on forever.
        if reads.paths.count == 20 { writer.setMediaFailure(nil) }
    }
    await user.read()
    // Each try reads it for its fingerprint, and once more with its details.
    #expect(twins.reads.paths == Array(repeating: place, count: 4))
    #expect(try library.item(place) == before.withColorLabel(.red))
    #expect(try library.catalog.database.itemIDsWithDueRead(among: [before.id]).isEmpty)

    library.catalog.writer.setMediaFailure(nil)
    try await library.rescanAll()
    #expect(try library.marks(ofPhoto: "a") == ["red"])
    #expect(try library.marks(ofPhoto: "b").isEmpty)
}

/// One photo waits for its second try when the NAS goes away. It doesn't wait any longer than the others.
@Test func losingTheNASAlsoEndsTheWaitForTheSecondTry() async throws {
    let (twins, user) = try await swappedTwins()
    let library = twins.library
    try await user.label(twins.path("a"), .red)
    try await user.label(twins.path("b"), .green)
    library.catalog.writer.setMediaFailure(.storageFailure, times: 1)
    library.nas.setBeforeHash { [reads = twins.reads] path in
        reads.add(path)
        // The first photo was read twice, and couldn't be saved.
        if reads.paths.count == 3 { throw ContentHashingError.unavailable }
    }
    await user.read()
    #expect(twins.reads.paths.count == 3)
    #expect(Set(twins.reads.paths).count == 2)
    let ids = try "ab".map { try library.item(twins.path($0)).id }
    #expect(try library.catalog.database.itemIDsWithDueRead(among: ids).isEmpty)
}

/// The catalog had both photos in each other's places, so both thumbnails are wrong. Nothing in
/// their keys changes.
@Test func thePicturesOfBothPlacesAreMadeAnew() async throws {
    let (twins, _) = try await swappedTwins()
    let library = twins.library
    let forgotten = Mutex<Set<String>>([])
    let indexer = makeIndexer(
        catalog: library.catalog, fileSystem: library.nas, decoder: library.nas.decoder, connection: library.nas,
        contentHasher: library.nas, clock: library.clock,
        forgetPictures: { item in forgotten.withLock { _ = $0.insert(item.path.displayPath) } }
    )
    try library.label(twins.path("a"))
    await indexer.readFingerprints(ofItems: [try library.item(twins.path("a")).id])
    await indexer.waitForFingerprints()
    #expect(forgotten.withLock { $0 } == [twins.path("a"), twins.path("b")])
}

/// A check can come before the read after a label: one of this folder, or one that looks for a photo that
/// is gone in the places of its twins. The item takes the photo then too, and keeps its ID. So the window
/// has to hear from the check that its picture is another one.
@Test(arguments: [false, true])
func aCheckThatComesFirstSaysWhichPicturesAreNew(looksForAMissingPhoto: Bool) async throws {
    let twins = try await TwinLibrary("abc", labels: ["c": .blue])
    let (library, user) = (twins.library, TwinUser(twins.library))
    twins.rearrange("ab ba")
    try await library.rescanAll()
    let before = try library.item(twins.path("a"))
    try #require(try before.contentFingerprint == fingerprint("a", size: 200))
    try await user.label(twins.path("a"), .red)
    var rescan = ScheduledRescan()
    if looksForAMissingPhoto {
        library.nas.remove(twins.path("c"))
        rescan = ScheduledRescan(ofFolders: [try library.folder("Library/c").id])
    }
    try await library.indexer.rescanScheduledFolders(&rescan)
    let after = try library.item(twins.path("a"))
    try #require(try after.contentFingerprint == fingerprint("b", size: 200))
    #expect(after.id == before.id)
    #expect(rescan.changes.itemIDsWithNewPictures.contains(before.id))
}

/// The changes that a check told the window, and nil where it said that it ended.
private final class ToldChanges: Sendable {
    let events = Mutex<[FoundChanges?]>([])

    /// Those that only name items with new pictures.
    static func onlyPictures(of itemIDs: Set<Int64>) -> FoundChanges {
        var changes = FoundChanges()
        changes.itemIDsWithNewPictures = itemIDs
        return changes
    }

    func checks(of library: MoveLibrary) -> ChangeChecks {
        ChangeChecks(
            store: library.catalog.database, indexer: library.indexer, clock: library.clock,
            pauseBeforeContinuing: {},
            report: { [self] event in
                switch event {
                case .found(let changes): events.withLock { $0.append(changes) }
                case .ended: events.withLock { $0.append(nil) }
                default: break
                }
            }
        )
    }
}

/// The check found the twin, and then the NAS was gone or the catalog couldn't be written. The window reads
/// everything again after that, but only the check knows whose pictures are other ones.
@Test(.timeLimit(.minutes(1)), arguments: [true, false])
func aCheckThatEndsEarlySaysWhichPicturesAreNew(isOutage: Bool) async throws {
    let (twins, user) = try await swappedTwins()
    let library = twins.library
    let id = try library.item(twins.path("a")).id
    // A folder that gets another name before the check ends early.
    library.nas.addFolders("Library/m")
    library.nas.addFile("Library/m/trip.jpg")
    _ = try await library.rescan("Library", policy: .folderOpen)
    try await library.indexEverything()
    // The check begins with those that were checked longest ago, so this one comes last.
    library.clock.advance(by: 1_000)
    _ = try await library.rescan("Library/n")
    let renamed = try library.folder("Library/m")
    library.nas.move("Library/m", to: "Library/k")
    try await user.label(twins.path("a"), .red)
    library.nas.addFile("Library/n/new.jpg")
    library.nas.setBeforeHash { [nas = library.nas, writer = library.catalog.writer] path in
        guard path == "Library/n/new.jpg" else { return }
        if isOutage { nas.setConnected(false) } else { writer.setMediaFailure(.storageFailure) }
    }
    let told = ToldChanges()
    let checks = told.checks(of: library)
    let folderIDs = try ["Library/a", "Library/m", "Library/n"].map { try library.folder($0).id }
    let end = await checks.runForUser(inFolders: folderIDs)
    switch end {
    case .lostVolume: #expect(isOutage)
    case .failed: #expect(!isOutage)
    default: Issue.record("The check got through")
    }
    try #require(try library.item(twins.path("a")).contentFingerprint == fingerprint("b", size: 200))
    // Before the end, which has the window read everything.
    var news = ToldChanges.onlyPictures(of: [id])
    let now = try library.folder("Library/k").path
    news.renamedFolders = [FolderRenames(
        newestCollectionID: 0, changes: [FolderPathChange(folderID: renamed.id, from: renamed.path, to: now)])]
    #expect(told.events.withLock { $0 } == [news, nil])

    guard isOutage else { return }
    // Going on with it doesn't make the picture anew once more.
    library.nas.setBeforeHash(nil)
    library.nas.setConnected(true)
    told.events.withLock { $0 = [] }
    await lookOnce(checks)
    let later = told.events.withLock { $0 }.compactMap(\.self)
    #expect(try later.contains { try $0.itemFolderIDs.contains(library.folder("Library/n").id) })
    #expect(later.allSatisfy { $0.itemIDsWithNewPictures.isEmpty && $0.renamedFolders.isEmpty })
}

/// I moved a labeled photo to a folder that I opened, and another photo is in its old place. The check begins
/// with that. If it can't read the other photo once more, nothing changes in the catalog, but the old picture
/// isn't what is there.
@Test(.timeLimit(.minutes(1)))
func aCheckSaysAtItsStartWhichPicturesAreNewAlsoIfNothingElseIs() async throws {
    let twins = try await TwinLibrary("ab", labels: ["a": .blue])
    let library = twins.library
    let path = twins.path("a")
    let before = try library.item(path)
    library.nas.move(path, to: "Library/n/moved.jpg")
    library.nas.addTwin(path, "d")
    _ = try await library.rescan("Library/n", policy: .folderOpen)
    let readCount = Mutex(0)
    library.nas.setBeforeHash { read in
        guard read == path, readCount.withLock({ $0 += 1; return $0 }) > 1 else { return }
        throw ContentHashingError.permissionDenied
    }
    let told = ToldChanges()
    _ = await told.checks(of: library).runForUser()
    try #require(readCount.withLock { $0 } > 1)
    #expect(try library.item(path) == before)
    // Nobody waits until the window has shown it.
    try await waitUntil { told.events.withLock { $0.contains(ToldChanges.onlyPictures(of: [before.id])) } }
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

// MARK: - What others do meanwhile

/// After many photos were labeled, the search for their twins takes many steps. Opening a folder
/// waits only for the one it is in, also if there is nothing to read.
@Test func anotherCallIsAnsweredBetweenTwoStepsOfTheSearch() async throws {
    let library = try MoveLibrary()
    let store = CountingStore(base: library.catalog.database)
    let indexer = library.indexer(reading: store)
    let steps = Mutex(0)
    let call = Mutex<Task<Int, Never>?>(nil)
    store.setBeforeDueReadLookup {
        guard steps.withLock({ $0 += 1; return $0 }) == 1 else { return }
        // On the actor, so the task lines up there at once (`readsOfMatching`).
        indexer.assumeIsolated { indexer in
            // As urgent as what the user does. The pass isn't.
            let task = Task(priority: .userInitiated) {
                indexer.readFingerprints(ofItems: [])
                return steps.withLock { $0 }
            }
            call.withLock { $0 = task }
        }
    }
    // None of them exists, so there is nothing to read.
    await indexer.readFingerprints(ofItems: Array(1_000_000..<1_010_000))
    await indexer.waitForFingerprints()
    store.setBeforeDueReadLookup(nil)
    let answeredAfter = try #require(await call.withLock { $0 }?.value)
    #expect(answeredAfter < steps.withLock { $0 })
}

/// The pass wanted to read four photos that had no fingerprint. While it reads the first one, a
/// check reads the others, two of them change places, and the user labels one of these.
@Test func aPhotoIsJudgedByWhatItIsWhenItsTurnComes() async throws {
    let twins = try await TwinLibrary("abcd", labels: [:], areHashed: false)
    let library = twins.library
    library.nas.setBeforeHash { [reads = twins.reads] path in
        reads.add(path)
        guard path == twins.path("a"), reads.paths.count == 1 else { return }
        for photo: Character in ["b", "c", "d"] {
            let item = try library.item(twins.path(photo))
            #expect(try library.catalog.database.saveFingerprint(fingerprint(photo, size: 200), of: item))
        }
        twins.rearrange("bc cb")
        try library.label(twins.path("b"), .red)
    }
    await library.indexer.readFingerprints(ofItems: "abcd".compactMap { twins.ids[$0] })
    await library.indexer.waitForFingerprints()
    // The one in place b is another photo now, so it is read again with its details. Because that
    // is c, the item in place c lost its fingerprint and is read, too. Nothing happened to d.
    #expect(twins.reads.paths == ["a", "b", "b", "c"].map(twins.path))
    library.nas.setBeforeHash(nil)
    for _ in 1...2 { try await library.rescanAll() }
    #expect(try library.marks(ofPhoto: "c") == ["red"])
    #expect(try library.marks(ofPhoto: "b").isEmpty)
}
