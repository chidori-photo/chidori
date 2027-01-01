// Covers "A copy never takes the label of a photo that is still in its place" and the scenarios after
// it in features/labeling/labels-and-moves.feature.
import Synchronization
import Testing
import ChidoriDomain
@testable import ChidoriServices
@testable import ChidoriPersistence

private let trip = "Library/Trips/Rome"
private let original = "Library/Trips/Rome/a.jpg"
private let copy = "Library/New/copy.jpg"

/// What can look at the folder of a copy, and what matches afterwards.
private enum Way: CaseIterable {
    /// Opening it, and then the small check that follows within minutes.
    case opening
    /// Opening it just before the daily check, which begins with what is left over.
    case openingBeforeTheDailyCheck
    case checkingOneFolder, checkingAllFolders, indexing
}

/// What was gone, and is back before anything has looked at it again.
private enum Gone: CaseIterable {
    case photo, folder, folderAbove
}

private extension MoveLibrary {
    /// A library in which `original` is red. `Rome` has a second photo without a label.
    static func withLabeledPhoto(batchSize: Int = 200) async throws -> MoveLibrary {
        let library = try MoveLibrary(batchSize: batchSize)
        library.nas.addFolders("Library/Trips", trip, "Library/New")
        library.nas.addPhoto(original, "a")
        library.nas.addPhoto(trip + "/b.jpg", "b")
        try await library.indexEverything()
        try await library.rescanAll()
        try await library.labelAndRead(original)
        return library
    }

    /// Takes something away, and lets a check notice.
    func takeAway(_ gone: Gone) async throws {
        let path = path(gone)
        nas.move(path, to: "Elsewhere")
        try await rescanAll()
        #expect(try items(original).map(\.isMissing) == [true])
    }

    func bringBack(_ gone: Gone) {
        nas.move("Elsewhere", to: path(gone))
    }

    func path(_ gone: Gone) -> String {
        switch gone {
        case .photo: original
        case .folder: trip
        case .folderAbove: "Library/Trips"
        }
    }

    func look(at folder: String = "Library/New", _ way: Way) async throws {
        switch way {
        case .opening:
            _ = try await rescan(folder, policy: .folderOpen)
            try await indexer.fingerprintWhatIsLeft()
        case .openingBeforeTheDailyCheck:
            _ = try await rescan(folder, policy: .folderOpen)
            try await rescanAll()
        case .checkingOneFolder:
            _ = try await rescan(folder)
        case .checkingAllFolders:
            try await rescanAll()
        case .indexing:
            _ = try queueFolders(catalog, [self.folder(folder).id])
            _ = try await indexer.runNextJob()
            try await indexer.fingerprintWhatIsLeft()
        }
    }

    func isMissing(_ path: String) throws -> [Bool] { try items(path).map(\.isMissing) }
}

@Test(arguments: Way.allCases, Gone.allCases)
private func aCopyNeverTakesTheLabelOfAPhotoThatIsBack(_ way: Way, _ gone: Gone) async throws {
    let library = try await MoveLibrary.withLabeledPhoto()
    let labeled = try library.item(original)
    try await library.takeAway(gone)
    library.bringBack(gone)
    library.nas.addPhoto(copy, "a")

    try await library.look(way)

    #expect(try library.labels(copy) == [nil])
    #expect(try !library.item(copy).isProvisional)
    #expect(try library.item(original).id == labeled.id)
    #expect(try library.labels(original) == [.red])
    #expect(try library.missingPaths().isEmpty)

    try await library.rescanAll()
    #expect(try library.labels(copy) == [nil])
    #expect(try library.labels(original) == [.red])
}

/// The same while the Mac still says that nothing is there, because something asked at the wrong moment.
///
/// - Parameter isNoticed: Whether a check has marked it missing, or it was only away for a moment.
@Test(arguments: Way.allCases, Gone.allCases.flatMap { [($0, true), ($0, false)] })
private func aCopyNeverTakesTheLabelWhileTheMacStillSaysThatThePhotoIsGone(
    _ way: Way, _ away: (gone: Gone, isNoticed: Bool)
) async throws {
    let library = try await MoveLibrary.withLabeledPhoto()
    let labeled = try library.item(original)
    library.nas.tellFolderTimes(by: library.clock)
    if away.isNoticed {
        try await library.takeAway(away.gone)
    } else {
        library.nas.move(library.path(away.gone), to: "Elsewhere")
    }
    try library.nas.cacheLookup(of: library.path(away.gone))
    library.bringBack(away.gone)
    library.nas.addPhoto(copy, "a")

    try await library.look(way)

    #expect(library.nas.hasClosedEverything)
    #expect(try library.labels(copy) == [nil])
    #expect(try library.item(original).id == labeled.id)
    #expect(try library.labels(original) == [.red])

    library.clock.advance(bySeconds: 60)
    try await library.rescanAll()
    #expect(try library.labels(copy) == [nil])
    #expect(try library.labels(original) == [.red])
    #expect(try library.missingPaths().isEmpty)
}

/// Another photo was in the old place just before, and the Mac still says its size and time. What is there is the
/// original again.
///
/// - Parameter away: The photo that was there, and whether a check has marked the original missing, or it was only
///   away for that moment.
@Test(arguments: Way.allCases, [InOldPlace.otherPhoto, .otherPhotoOfTheSameSize].flatMap { [($0, true), ($0, false)] })
private func aCopyNeverTakesTheLabelWhileTheMacStillSaysTheSizeOfAnotherPhoto(
    _ way: Way, _ away: (other: InOldPlace, isNoticed: Bool)
) async throws {
    let library = try await MoveLibrary.withLabeledPhoto()
    let labeled = try library.item(original)
    library.nas.tellFolderTimes(by: library.clock)
    if away.isNoticed {
        try await library.takeAway(.photo)
    } else {
        library.nas.move(original, to: "Elsewhere")
    }
    away.other.put(on: library.nas)
    try library.nas.cacheLookup(of: original)
    library.bringBack(.photo)
    library.nas.addPhoto(copy, "a")

    try await library.look(way)

    #expect(library.nas.hasClosedEverything)
    #expect(try library.labels(copy) == [nil])
    #expect(try library.item(original).id == labeled.id)
    #expect(try library.labels(original) == [.red])
    #expect(try library.missingPaths().isEmpty)
}

/// The photo is back, but can't be opened yet, such as one that another program has locked. So only looking it up
/// says something, and that is still the size of the photo that was there for a moment.
@Test(arguments: Way.allCases)
private func aCopyNeverTakesTheLabelOfAPhotoThatIsBackAndCannotBeOpened(_ way: Way) async throws {
    let library = try await MoveLibrary.withLabeledPhoto()
    library.nas.tellFolderTimes(by: library.clock)
    try await library.takeAway(.photo)
    InOldPlace.otherPhoto.put(on: library.nas)
    try library.nas.cacheLookup(of: original)
    library.bringBack(.photo)
    library.nas.failOpening(of: original, FileSystemError.permissionDenied)
    library.nas.addPhoto(copy, "a")

    for _ in 1...2 {
        try await library.look(way)
        #expect(try library.labels(copy) == [nil])
        #expect(try library.item(copy).isProvisional)
        library.clock.advance(bySeconds: 60)
    }
    library.nas.failOpening(of: original, nil)
    try await library.rescanAll()

    #expect(try library.labels(copy) == [nil])
    #expect(try library.labels(original) == [.red])
    #expect(try library.missingPaths().isEmpty)
}

/// The label is on the copy, and the photo that is back has none. It isn't taken for the moved one either.
@Test func aPhotoStaysInItsPlaceWhileTheMacStillSaysThatItIsGoneAlsoIfTheLabelIsOnTheCopy() async throws {
    let library = try await MoveLibrary.withLabeledPhoto()
    try library.label(original, nil)
    let photo = try library.item(original)
    library.nas.tellFolderTimes(by: library.clock)
    try await library.takeAway(.photo)
    try library.nas.cacheLookup(of: original)
    library.bringBack(.photo)
    library.nas.addPhoto(copy, "a")
    _ = try await library.rescan("Library/New", policy: .folderOpen)
    try library.label(copy, .blue)

    try await library.indexer.fingerprintWhatIsLeft()

    #expect(try library.item(original).id == photo.id)
    #expect(try library.labels(original) == [nil])
    #expect(try library.labels(copy) == [.blue])
}

/// The Mac still says that the photo is in its old place. Its fingerprint is read there, because the new photo
/// is like it, and that finds out. So nobody can tell yet, and the new one doesn't count as a copy for good.
@Test(arguments: Way.allCases)
private func aLabelFollowsAMovedPhotoAlsoIfTheMacStillSaysThatItIsInItsOldPlace(_ way: Way) async throws {
    let library = try await MoveLibrary.withLabeledPhoto()
    let labeled = try library.item(original)
    library.nas.tellFolderTimes(by: library.clock)
    try library.nas.cacheLookup(of: original)
    library.nas.move(original, to: copy)

    try await library.look(way)
    library.clock.advance(bySeconds: 60)
    try await library.rescanAll()

    #expect(try library.item(copy).id == labeled.id)
    #expect(try library.labels(copy) == [.red])
}

/// The same for a folder that no check may read, because its first indexing never finished. Only the
/// photo itself comes back.
@Test func aPhotoComesBackByItselfIfItsFolderWaitsForIndexing() async throws {
    let library = try await MoveLibrary.withLabeledPhoto()
    try await library.takeAway(.folder)
    let folder = try library.folder(trip)
    try await library.catalog.database.dbQueue.write { db in
        try db.execute(
            sql: "UPDATE folders SET last_checked_at = NULL, index_state = 'notIndexed' WHERE id = ?",
            arguments: [folder.id]
        )
    }
    library.bringBack(.folder)
    library.nas.addPhoto(copy, "a")

    try await library.look(.opening)

    #expect(try library.labels(copy) == [nil])
    #expect(try library.labels(original) == [.red])
    #expect(try library.isMissing(original) == [false])
    #expect(try !library.folder(trip).isMissing)
}

/// The window has to load the folder again, or it would go on showing the photo as missing.
@Test(arguments: Gone.allCases)
private func whatIsBackIsReported(_ gone: Gone) async throws {
    let library = try await MoveLibrary.withLabeledPhoto()
    try await library.takeAway(gone)
    library.bringBack(gone)
    library.nas.addPhoto(copy, "a")
    _ = try await library.rescan("Library/New", policy: .folderOpen)

    var check = ScheduledRescan(readingWhatIsLeftAfter: nil)
    try await library.indexer.rescanScheduledFolders(&check)

    #expect(try check.changes.itemFolderIDs.contains(library.folder(trip).id))
    #expect(check.changes.hasFolderChanges == (gone != .photo))
    // The copy, and then the original, once. In a folder that is back, the original is also read when it is
    // found there, because by then it has a copy, whose fingerprint may be from before twins changed places.
    #expect(check.hashAttempts == (gone == .photo ? 2 : 3))
}

/// A photo that was really moved gets its label as before.
@Test(arguments: Way.allCases, Gone.allCases)
private func aMovedPhotoStillGetsItsLabel(_ way: Way, _ gone: Gone) async throws {
    let library = try await MoveLibrary.withLabeledPhoto()
    let labeled = try library.item(original)
    try await library.takeAway(gone)
    library.nas.addPhoto(copy, "a")

    try await library.look(way)

    #expect(try library.item(copy).id == labeled.id)
    #expect(try library.labels(copy) == [.red])
    #expect(try library.items(original).isEmpty)
}

/// Nobody knows whether the original is there. So nothing is decided, and nothing is noted down
/// that would keep the next check from deciding it.
@Test(arguments: Way.allCases, Gone.allCases)
private func nothingIsMatchedIfTheOldPlaceDoesNotAnswer(_ way: Way, _ gone: Gone) async throws {
    let library = try await MoveLibrary.withLabeledPhoto()
    try await library.takeAway(gone)
    library.nas.addPhoto(copy, "a")
    let silent = switch gone {
    case .photo: original
    case .folder: trip
    case .folderAbove: "Library/Trips"
    }
    library.nas.failLookup(of: silent, .permissionDenied)

    try await library.look(way)

    #expect(try library.labels(copy) == [nil])
    #expect(try library.item(copy).isProvisional)
    #expect(try library.labels(original) == [.red])
    #expect(try library.isMissing(original) == [true])

    library.nas.failLookup(of: silent, nil)
    try await library.rescanAll()
    #expect(try library.labels(copy) == [.red])
}

/// The photo is there, but can't be read, so nobody knows whether it is the original.
@Test func nothingIsMatchedIfTheFileInTheOldPlaceCannotBeRead() async throws {
    let library = try await MoveLibrary.withLabeledPhoto()
    try await library.takeAway(.photo)
    library.bringBack(.photo)
    library.nas.addPhoto(copy, "a")
    library.nas.setBeforeHash { if $0 == original { throw ContentHashingError.permissionDenied } }

    try await library.look(.opening)

    #expect(try library.labels(copy) == [nil])
    #expect(try library.item(copy).isProvisional)
    #expect(try library.isMissing(original) == [true])

    library.nas.setBeforeHash(nil)
    try await library.look(.opening)
    #expect(try library.labels(copy) == [nil])
    #expect(try library.labels(original) == [.red])
    #expect(try library.missingPaths().isEmpty)
}

/// During an outage macOS can say that nothing is there. The check ends then, without a match.
@Test(arguments: Gone.allCases)
private func anOutageDuringTheLookupMatchesNothing(_ gone: Gone) async throws {
    let library = try await MoveLibrary.withLabeledPhoto()
    try await library.takeAway(gone)
    library.bringBack(gone)
    library.nas.addPhoto(copy, "a")
    _ = try await library.rescan("Library/New", policy: .folderOpen)
    library.nas.setBeforeLookup { [nas = library.nas] name in
        if original.hasPrefix(name) { nas.setConnected(false) }
    }

    await #expect(throws: IndexingError.self) { try await library.indexer.fingerprintWhatIsLeft() }

    #expect(try library.labels(copy) == [nil])
    #expect(try library.item(copy).isProvisional)
    #expect(try library.isMissing(original) == [true])

    library.nas.setBeforeLookup(nil)
    library.nas.setConnected(true)
    try await library.indexer.fingerprintWhatIsLeft()
    #expect(try library.labels(copy) == [nil])
    #expect(try library.labels(original) == [.red])
    #expect(try library.missingPaths().isEmpty)
}

/// Stopping, or opening a folder, ends the check during the lookup. What it leaves can be finished later.
@Test(arguments: Gone.allCases)
private func theCheckMakesWayDuringTheLookup(_ gone: Gone) async throws {
    let library = try await MoveLibrary.withLabeledPhoto()
    try await library.takeAway(gone)
    library.nas.addPhoto(copy, "a")
    _ = try await library.rescan("Library/New", policy: .folderOpen)
    // The lookup waits until the test has stopped the check.
    let gate = TestGate()
    let hasBegun = Mutex(false)
    library.nas.setBeforeLookup { name in
        guard original.hasPrefix(name) else { return }
        hasBegun.withLock { $0 = true }
        gate.wait()
    }
    defer { gate.open() }
    let check = Task { try await library.indexer.fingerprintWhatIsLeft() }
    try await waitUntil { hasBegun.withLock { $0 } }
    check.cancel()
    gate.open()

    await #expect(throws: CancellationError.self) { try await check.value }
    #expect(try library.labels(copy) == [nil])
    #expect(try library.item(copy).isProvisional)
    #expect(try library.isMissing(original) == [true])

    library.nas.setBeforeLookup(nil)
    try await library.indexer.fingerprintWhatIsLeft()
    #expect(try library.labels(copy) == [.red])
}

/// The NAS goes away after it said that both files are there. The check ends then, as after any failed
/// read, instead of waiting for each of the others.
@Test func anOutageWhileTheFileInTheOldPlaceIsLookedAtEndsTheCheck() async throws {
    let library = try await MoveLibrary.withLabeledPhoto()
    let second = trip + "/b.jpg"
    for path in [original, second] { library.nas.remove(path) }
    try await library.rescanAll()
    #expect(try library.missingPaths() == [original, second])
    for (path, content) in [(original, "a"), (second, "b"), (copy, "a"), ("Library/New/b.jpg", "b")] {
        library.nas.addPhoto(path, Character(content))
    }
    _ = try await library.rescan("Library/New", policy: .folderOpen)
    let count = Mutex(0)
    library.nas.setBeforeLookup { [nas = library.nas] name in
        guard name == original, count.withLock({ $0 += 1; return $0 }) == 2 else { return }
        nas.failLookup(of: original, .ioFailure(60))
        nas.setConnected(false)
    }

    await #expect(throws: IndexingError.self) { try await library.indexer.fingerprintWhatIsLeft() }

    #expect(library.nas.lookups.last == original)
    #expect(try library.item(copy).isProvisional)
    #expect(try library.labels(copy) == [nil])
}

/// The same photo is there with another time, and the catalog knows it already as a photo of its own.
/// So the missing one can't come back, but a new copy gets nothing either.
@Test(.timeLimit(.minutes(1)))
func aNewCopyGetsNothingWhileAnotherItemHasTheOldPlace() async throws {
    let library = try await MoveLibrary.withLabeledPhoto()
    try await library.takeAway(.photo)
    InOldPlace.touchedOriginal.put(on: library.nas)
    library.nas.addPhoto("Library/New/first.jpg", "a")
    try await library.rescanAll()
    #expect(try library.items(original).count == 2)
    #expect(try library.allItems().allSatisfy { !$0.isProvisional })

    library.nas.addPhoto(copy, "a")
    try await library.look(.opening)

    #expect(try library.labels(copy) == [nil])
    #expect(try !library.item(copy).isProvisional)
    #expect(try library.items(original).filter(\.isMissing).map(\.colorLabel) == [.red])
}

/// Two folders in one that is missing. One lookup answers for both, and if that is back, its photos
/// are found with their folders.
@Test(arguments: ["gone", "back", "silent"])
func photosInSeveralFoldersOfAMissingOneTakeOneLookup(state: String) async throws {
    let library = try await MoveLibrary.withLabeledPhoto()
    let other = "Library/Trips/Oslo/c.jpg"
    library.nas.addFolders("Library/Trips/Oslo")
    library.nas.addPhoto(other, "c")
    try await library.rescanAll()
    try await library.indexEverything()
    try await library.rescanAll()
    try await library.labelAndRead(other)
    try await library.takeAway(.folderAbove)
    if state == "back" { library.bringBack(.folderAbove) }
    if state == "silent" { library.nas.failLookup(of: "Library/Trips", .permissionDenied) }
    library.nas.addPhoto(copy, "a")
    library.nas.addPhoto("Library/New/copy2.jpg", "c")
    _ = try await library.rescan("Library/New", policy: .folderOpen)
    let before = library.nas.lookups.count

    try await library.indexer.fingerprintWhatIsLeft()

    let label: Label? = state == "gone" ? .red : nil
    #expect(try library.labels(copy) == [label])
    #expect(try library.labels("Library/New/copy2.jpg") == [label])
    #expect(try library.missingPaths().contains(original) == (state == "silent"))
    #expect(try library.missingPaths().contains(other) == (state == "silent"))
    let names = library.nas.lookups.dropFirst(before).filter { $0.hasPrefix("Library/Trips") }
    if state == "back" {
        // The folder is found again by another one. In the second round, each photo that is there
        // is looked up as the original of a copy, once.
        #expect(names.sorted() == ["Library/Trips", "Library/Trips", other, original].sorted())
    } else {
        // The check matches at its start and at its end. After the first time, nothing is left if the
        // folder is gone.
        #expect(names == (state == "gone" ? ["Library/Trips"] : ["Library/Trips", "Library/Trips"]))
    }
}

/// What is in the old place by now, and whether the label may move.
private enum InOldPlace: CaseIterable {
    case otherPhoto, otherPhotoOfTheSameSize, twin, folder
    /// Only the time of the original has changed.
    case touchedOriginal

    var isOriginal: Bool { self == .touchedOriginal }

    func put(on nas: FakeNAS) {
        let (size, time): (Int64, Int64) = (100 + 97, 97_000)
        switch self {
        case .otherPhoto: nas.addFile(original, size: 500, modified: 5_000, content: "e")
        case .otherPhotoOfTheSameSize: nas.addFile(original, size: size, modified: 5_000, content: "e")
        case .twin: nas.addFile(original, size: size, modified: time, content: "e")
        case .folder: nas.addFolders(original)
        case .touchedOriginal: nas.addFile(original, size: size, modified: 5_000, content: "a")
        }
    }
}

@Test(arguments: InOldPlace.allCases)
private func onlyTheOriginalInTheOldPlaceKeepsTheLabel(_ found: InOldPlace) async throws {
    let library = try await MoveLibrary.withLabeledPhoto()
    try await library.takeAway(.photo)
    found.put(on: library.nas)
    library.nas.addPhoto(copy, "a")
    let reads = Mutex<Set<String>>([])
    library.nas.setBeforeHash { path in _ = reads.withLock { $0.insert(path) } }

    try await library.look(.opening)
    #expect(try library.labels(copy) == [found.isOriginal ? nil : .red])
    // A photo of another size can't be the original.
    #expect(reads.withLock { $0.contains(original) } == ![.otherPhoto, .folder].contains(found))

    try await library.rescanAll()
    #expect(try library.labels(copy) == [found.isOriginal ? nil : .red])
    #expect(try library.labels(original) == (found == .folder ? [] : [found.isOriginal ? .red : nil]))
    #expect(try library.missingPaths().isEmpty)
}

/// What is in the old place for good and can't be opened.
private enum Unopenable: CaseIterable {
    case otherPhoto, folder
    /// It can be the photo itself.
    case photoOfTheSameSize
    /// The Mac doesn't know its name when it is opened, so it says that nothing is there.
    case unknownToTheMac
    /// Not for a reason of its own: the NAS doesn't answer in time.
    case tooSlow

    var holdsUpOnlyOnce: Bool { ![.photoOfTheSameSize, .tooSlow].contains(self) }

    func put(on nas: FakeNAS) {
        let (found, error): (InOldPlace, any Error) = switch self {
        case .otherPhoto: (.otherPhoto, FileSystemError.permissionDenied)
        case .folder: (.folder, FileSystemError.permissionDenied)
        case .photoOfTheSameSize: (.otherPhotoOfTheSameSize, FileSystemError.permissionDenied)
        case .unknownToTheMac: (.otherPhoto, FileSystemError.notFound)
        case .tooSlow: (.otherPhoto, NASReadError.timedOut)
        }
        found.put(on: nas)
        nas.failOpening(of: original, error)
    }
}

/// It is only looked up then, and the Mac could say what was there before the photo was back. So the label waits at
/// first. 45 seconds later, the same answer can't be from before the first one, and the label doesn't wait for good.
@Test(arguments: [Way.opening, .checkingAllFolders], Unopenable.allCases)
private func whatCannotBeOpenedInTheOldPlaceHoldsUpTheLabelOnlyOnce(_ way: Way, _ found: Unopenable) async throws {
    let library = try await MoveLibrary.withLabeledPhoto()
    let labeled = try library.item(original)
    // Or the same check finds out that the photo is gone.
    if way == .opening { try await library.takeAway(.photo) } else { library.nas.move(original, to: "Elsewhere") }
    found.put(on: library.nas)
    library.nas.addPhoto(copy, "a")

    for wait in [0, 44_999] as [Int64] {
        library.clock.advance(by: wait)
        try await library.look(way)
        #expect(try library.labels(copy) == [nil])
        #expect(try library.item(copy).isProvisional)
    }
    library.clock.advance(by: 1)
    try await library.look(way)

    #expect(library.nas.hasClosedEverything)
    #expect(try (library.item(copy).id == labeled.id) == found.holdsUpOnlyOnce)
    #expect(try library.labels(copy) == [found.holdsUpOnlyOnce ? .red : nil])
}

/// What counts is when the NAS was asked, not when it answered.
@Test func aSlowAnswerAboutWhatCannotBeOpenedStillMakesTheLabelWait() async throws {
    let library = try await MoveLibrary.withLabeledPhoto()
    try await library.takeAway(.photo)
    Unopenable.otherPhoto.put(on: library.nas)
    library.nas.addPhoto(copy, "a")
    try await library.look(.opening)
    library.clock.advance(by: 44_000)
    library.nas.setBeforeLookup { [clock = library.clock] name in
        // Before the last look, and twice during it.
        if name == original { clock.advance(by: 600) }
    }

    try await library.look(.opening)

    #expect(library.clock.awakeTime() > .seconds(45))
    #expect(try library.labels(copy) == [nil])
}

/// Whatever was there before says nothing about this time.
@Test func whatCannotBeOpenedHoldsUpTheLabelOnceMoreIfThePhotoWasFoundInBetween() async throws {
    let library = try await MoveLibrary.withLabeledPhoto()
    for name in ["first", "second"] {
        try await library.takeAway(.photo)
        Unopenable.otherPhoto.put(on: library.nas)
        library.nas.addPhoto("Library/New/\(name).jpg", "a")
        try await library.look(.opening)
        #expect(try library.labels("Library/New/\(name).jpg") == [nil])

        library.nas.failOpening(of: original, nil)
        library.bringBack(.photo)
        library.clock.advance(bySeconds: 60)
        try await library.rescanAll()
        #expect(try library.labels(original) == [.red])
        #expect(try library.missingPaths().isEmpty)
    }
}

/// The share ignores case, so a folder can come back under another spelling, and a new file can be in
/// the old place itself.
@Test(arguments: [true, false])
func anotherSpellingIsTheSamePlace(isWholeFolder: Bool) async throws {
    let library = try await MoveLibrary.withLabeledPhoto()
    let labeled = try library.item(original)
    if isWholeFolder {
        try await library.takeAway(.folder)
        library.nas.move("Elsewhere", to: "Library/Trips/ROME")
        library.nas.addPhoto(copy, "a")
        try await library.look(.opening)
        #expect(try library.labels(copy) == [nil])
    } else {
        try await library.takeAway(.photo)
        library.nas.remove("Elsewhere")
        // The same photo with another time.
        library.nas.addFile("Library/Trips/Rome/A.JPG", size: 197, modified: 5_000, content: "a")
        try await library.look(at: trip, .opening)
    }
    let found = try #require(library.allItems().first { $0.id == labeled.id })
    #expect(!found.isMissing)
    #expect(found.colorLabel == .red)
    #expect(try library.missingPaths().isEmpty)
}

/// One answer about the missing folder is enough for all photos of a step.
@Test func aMovedFolderWithManyPhotosIsLookedUpOnlyAFewTimes() async throws {
    let library = try MoveLibrary()
    library.nas.addFolders("Library/Old", "Library/Old/Inside")
    for number in 0..<30 {
        library.nas.addFile("Library/Old/\(number).jpg", size: 1_000 + Int64(number))
        library.nas.addFile("Library/Old/Inside/\(number).jpg", size: 2_000 + Int64(number))
    }
    try await library.indexEverything()
    try await library.rescanAll()
    for number in 0..<30 {
        try library.label("Library/Old/\(number).jpg")
        try library.label("Library/Old/Inside/\(number).jpg")
    }
    library.nas.move("Library/Old", to: "Library/Other/Old")
    try await library.rescanAll()
    try await library.indexEverything()
    let before = library.nas.lookups.count

    try await library.indexer.fingerprintWhatIsLeft()

    #expect(try library.missingPaths().isEmpty)
    #expect(try library.labels("Library/Other/Old/7.jpg") == [.red])
    let names = library.nas.lookups.dropFirst(before).filter { $0.hasPrefix("Library/Old") }
    #expect(Set(names) == ["Library/Old"])
    #expect(names.count <= 3, "\(names.count)")
}

private extension MoveLibrary {
    /// A library whose photos have moved from `Library/Old` to `Library/New`. Both folders were
    /// opened since, and nothing has matched.
    static func withMovedPhotos(_ count: Int, labeled: Range<Int>, areTwins: Bool = false) async throws -> MoveLibrary {
        let library = try MoveLibrary()
        library.nas.addFolders("Library/Old", "Library/New")
        for number in 0..<count {
            // The fake knows 16 contents, so at most 15 are twins of each other.
            let content = Array("0123456789abcde")[number % 15]
            let size = 1_000 + Int64(areTwins ? number / 15 : number)
            library.nas.addFile("Library/Old/\(number).jpg", size: size, content: content)
        }
        try await library.indexEverything()
        try await library.rescanAll()
        for number in labeled { try library.label("Library/Old/\(number).jpg") }
        for number in 0..<count { library.nas.move("Library/Old/\(number).jpg", to: "Library/New/\(number).jpg") }
        for folder in ["Library/Old", "Library/New"] { _ = try await library.rescan(folder, policy: .folderOpen) }
        return library
    }
}

/// If the user opens folders all the time, no check gets to its end. What it has looked up until then
/// must not be lost, or a photo would never get its label back.
@Test func matchesAreSavedInSteps() async throws {
    let library = try await MoveLibrary.withMovedPhotos(50, labeled: 0..<50)
    var left = 50
    while left > 0 {
        let lookups = Mutex(0)
        let check = Mutex<Task<Void, any Error>?>(nil)
        library.nas.setBeforeLookup { name in
            guard name.hasPrefix("Library/Old/") else { return }
            if lookups.withLock({ $0 += 1; return $0 }) == 30 { check.withLock { $0?.cancel() } }
        }
        let task = check.withLock { check in
            let task = Task { try await library.indexer.fingerprintWhatIsLeft() }
            check = task
            return task
        }
        let result = await task.result
        library.nas.setBeforeLookup(nil)
        let count = try library.missingPaths().count
        #expect(count == max(left - 20, 0))
        if count > 0 { #expect(throws: CancellationError.self) { try result.get() } }
        guard count < left else { return }
        left = count
    }
}

/// Labeled photos that left a folder that is still there are looked up once each. Others have nothing
/// that could end on the wrong photo.
@Test func eachLabelThatMovesTakesOneLookup() async throws {
    let library = try await MoveLibrary.withMovedPhotos(6, labeled: 0..<4)
    // Two copies of one photo are no match, and neither is a photo that is nowhere.
    library.nas.addFile("Library/New/3 copy.jpg", size: 1_003, content: "3")
    library.nas.remove("Library/New/5.jpg")
    _ = try await library.rescan("Library/New", policy: .folderOpen)
    let before = library.nas.lookups.count

    try await library.indexer.fingerprintWhatIsLeft()

    let names = library.nas.lookups.dropFirst(before).filter { $0.hasPrefix("Library/Old") }
    #expect(names.sorted() == (0..<3).map { "Library/Old/\($0).jpg" })
    #expect(try library.presentPaths("Library/Old").isEmpty)
    #expect(try library.missingPaths().filter { $0.hasPrefix("Library/Old") } == ["Library/Old/3.jpg", "Library/Old/5.jpg"])
}

/// Between the last look at the old place and the match, nothing else is read that could take long.
@Test func theOldPlacesAreLookedUpLast() async throws {
    let library = try await MoveLibrary.withMovedPhotos(4, labeled: 0..<4, areTwins: true)
    // Only the read of the new places right before matching counts, not the one for their fingerprints.
    let events = Mutex<[String]>([])
    library.nas.setBeforeHash { name in events.withLock { $0.append(name) } }
    library.nas.setBeforeLookup { name in
        if name.hasPrefix("Library/Old/") { events.withLock { $0.append(name) } }
    }
    try await library.indexer.fingerprintWhatIsLeft()

    let names = events.withLock { $0 }
    let first = try #require(names.firstIndex { $0.hasPrefix("Library/Old/") })
    #expect(names[first...].allSatisfy { $0.hasPrefix("Library/Old/") }, "\(names)")
    #expect(try library.labels("Library/New/2.jpg") == [.red])
}

/// Photos that were taken together can all be twins of each other. Each match asks for its twins, but
/// they are read once for all.
@Test func manyTwinsThatMovedAreReadOnlyAFewTimes() async throws {
    let library = try await MoveLibrary.withMovedPhotos(75, labeled: 0..<75, areTwins: true)
    let reads = Mutex<[String: Int]>([:])
    library.nas.setBeforeHash { name in reads.withLock { $0[name, default: 0] += 1 } }

    try await library.indexer.fingerprintWhatIsLeft()

    #expect(try library.missingPaths().isEmpty)
    // For its fingerprint, as a twin, as the new place of its label, and as a twin with that label.
    #expect(reads.withLock { $0.values.max() } == 4)
}

/// The photo looked as if it had nothing to lose, so nobody looked in its old place. The user gives it
/// or the copy a label right before the match.
@Test(arguments: [original, copy])
func aLabelGivenRightBeforeTheMatchStaysWhereItWasGiven(place: String) async throws {
    let library = try await MoveLibrary.withLabeledPhoto()
    try library.label(original, nil)
    try await library.takeAway(.photo)
    library.bringBack(.photo)
    library.nas.addPhoto(copy, "a")
    library.catalog.writer.setBeforeMatch { try? library.label(place, .blue) }

    try await library.look(.opening)

    library.catalog.writer.setBeforeMatch(nil)
    for _ in 0..<2 {
        #expect(try library.labels(copy) == [place == copy ? .blue : nil])
        #expect(try library.labels(original) == [place == original ? .blue : nil])
        try await library.rescanAll()
    }
    #expect(try !library.item(copy).isProvisional)
}

/// The same for a photo that was really moved. It must not count as compared, or its label would stay
/// with the missing item for good.
@Test func aMovedPhotoGetsTheLabelGivenRightBeforeTheMatch() async throws {
    let library = try await MoveLibrary.withLabeledPhoto()
    try library.label(original, nil)
    library.nas.move(original, to: copy)
    for folder in [trip, "Library/New"] { _ = try await library.rescan(folder, policy: .folderOpen) }
    library.catalog.writer.setBeforeMatch {
        // Later, the photo isn't there anymore.
        if (try? library.isMissing(original)) == [true] { try? library.label(original, .blue) }
    }

    try await library.indexer.fingerprintWhatIsLeft()

    #expect(try library.labels(copy) == [.blue])
    #expect(try library.items(original).isEmpty)
}

/// All photos that are back in a folder come back in one step, and those that are really gone are
/// matched right after, in the same check.
@Test func someAreBackAndOthersMoved() async throws {
    let library = try MoveLibrary(batchSize: 3)
    library.nas.addFolders("Library/Old", "Library/New")
    let numbers = 0..<8
    for number in numbers {
        library.nas.addFile("Library/Old/\(number).jpg", size: 1_000 + Int64(number))
    }
    try await library.indexEverything()
    try await library.rescanAll()
    for number in numbers { try library.label("Library/Old/\(number).jpg") }
    for number in numbers { library.nas.remove("Library/Old/\(number).jpg") }
    _ = try await library.rescan("Library/Old", policy: .folderOpen)
    for number in numbers {
        library.nas.addFile("Library/New/\(number).jpg", size: 1_000 + Int64(number))
        if number.isMultiple(of: 2) { library.nas.addFile("Library/Old/\(number).jpg", size: 1_000 + Int64(number)) }
    }

    try await library.look(.opening)

    for number in numbers {
        let isBack = number.isMultiple(of: 2)
        #expect(try library.labels("Library/New/\(number).jpg") == [isBack ? nil : .red], "\(number)")
        #expect(try library.labels("Library/Old/\(number).jpg") == (isBack ? [.red] : []), "\(number)")
    }
    #expect(try library.missingPaths().isEmpty)
    #expect(try library.allItems().allSatisfy { !$0.isProvisional })
}

private let twin = trip + "/twin.jpg"

private extension MoveLibrary {
    /// Like `withLabeledPhoto`, but `original` has a twin without a label, and the two changed places
    /// while their folder was away. Nothing has looked there since.
    static func withSwappedTwins() async throws -> MoveLibrary {
        let library = try await withLabeledPhoto()
        library.nas.addFile(twin, size: 197, modified: 97_000, content: "c")
        try await library.indexEverything()
        try await library.rescanAll()
        library.nas.move(trip, to: "Elsewhere")
        _ = try await library.rescan("Library/Trips", policy: .folderOpen)
        #expect(try library.isMissing(original) == [true])

        library.nas.move("Elsewhere", to: trip)
        library.nas.addPhoto(twin, "a")
        library.nas.addFile(original, size: 197, modified: 97_000, content: "c")
        return library
    }
}

/// Nothing in a listing shows that the two changed places while their folder was away. The check looks
/// for the twins of missing photos before it finds the folder again.
@Test func twinsThatSwapWhileTheirFolderIsAwayKeepTheirLabels() async throws {
    let library = try await MoveLibrary.withSwappedTwins()
    let labeled = try library.item(original)

    try await library.rescanAll()

    #expect(try library.item(twin).id == labeled.id)
    #expect(try library.labels(twin) == [.red])
    #expect(try library.labels(original) == [nil])
}

/// The same with a copy elsewhere. The photo is in the place of its twin, so two files can be the one
/// that was labeled. As always then, neither gets the label.
@Test(arguments: Way.allCases)
private func aCopyNeverTakesTheLabelOfATwinThatChangedPlaces(_ way: Way) async throws {
    let library = try await MoveLibrary.withSwappedTwins()
    let labeled = try library.item(original)
    library.nas.addPhoto(copy, "a")

    try await library.look(way)

    for _ in 0..<2 {
        #expect(try library.labels(copy) == [nil])
        #expect(try library.item(twin).contentFingerprint == labeled.contentFingerprint)
        #expect(try library.labels(twin) == [nil])
        let missing = try library.items(original).filter(\.isMissing)
        #expect(missing.map(\.id) == [labeled.id])
        #expect(missing.map(\.colorLabel) == [.red])
        try await library.rescanAll()
    }
}

/// The photo took the place of its twin, and the Mac still says what was there the moment before: nothing, or a
/// photo of another size. The twin has no label, but the one of the photo rests on what is in its place.
@Test(arguments: [true, false])
func aCopyNeverTakesTheLabelWhileTheMacStillSaysWhatWasInThePlaceOfTheTwin(wasEmpty: Bool) async throws {
    let library = try await MoveLibrary.withLabeledPhoto()
    library.nas.addFile(twin, size: 197, modified: 97_000, content: "c")
    try await library.indexEverything()
    try await library.rescanAll()
    library.nas.tellFolderTimes(by: library.clock)
    library.nas.remove(original)
    library.nas.remove(twin)
    if !wasEmpty { library.nas.addFile(twin, size: 500, modified: 5_000, content: "e") }
    try library.nas.cacheLookup(of: twin)
    library.nas.addPhoto(twin, "a")
    library.nas.addPhoto(copy, "a")
    for folder in [trip, "Library/New"] { _ = try await library.rescan(folder, policy: .folderOpen) }

    try await library.indexer.fingerprintWhatIsLeft()

    #expect(try library.labels(copy) == [nil])
    #expect(try library.isMissing(twin) == [false])
    #expect(try library.items(original).map(\.colorLabel) == [.red])
}

private extension MoveLibrary {
    /// A check that reads what is left, during which `twin` can or can't be read.
    func check(twinIsReadable: Bool) async throws {
        nas.setBeforeHash { if !twinIsReadable, $0 == twin { throw ContentHashingError.ioFailure(60) } }
        try await indexer.fingerprintWhatIsLeft()
        nas.setBeforeHash(nil)
    }
}

/// The photo is in the place of its twin, and just then the NAS is too slow to say so.
@Test func aTwinThatFailsOnceDoesNotGiveTheLabelToACopy() async throws {
    let library = try await MoveLibrary.withSwappedTwins()
    library.nas.addPhoto(copy, "a")
    _ = try await library.rescan("Library/New", policy: .folderOpen)

    try await library.check(twinIsReadable: false)
    #expect(try library.item(copy).isProvisional)
    for _ in 0..<2 {
        #expect(try library.labels(copy) == [nil])
        #expect(try library.items(original).filter(\.isMissing).map(\.colorLabel) == [.red])
        try await library.rescanAll()
    }
    #expect(try !library.item(copy).isProvisional)
}

/// A damaged file would hold up the label for good. It does so in one check, also if that is
/// interrupted, and once more after quitting. Other photos don't wait for it.
@Test(arguments: [false, true])
func aTwinThatCannotBeReadHoldsUpOnlyItsPhotoAndOnlyOnce(quits: Bool) async throws {
    var library = try await MoveLibrary.withLabeledPhoto()
    let other = (old: trip + "/other.jpg", new: "Library/New/other.jpg")
    library.nas.addFile(twin, size: 197, modified: 97_000, content: "c")
    // It has the size of the first, but another time.
    library.nas.addFile(other.old, size: 197, modified: 3_000, content: "d")
    try await library.indexEverything()
    try await library.rescanAll()
    try await library.labelAndRead(other.old)
    library.nas.move(original, to: copy)
    library.nas.move(other.old, to: other.new)
    for folder in [trip, "Library/New"] { _ = try await library.rescan(folder, policy: .folderOpen) }

    library.nas.setBeforeHash { if $0 == twin { throw ContentHashingError.permissionDenied } }
    var rescan = ScheduledRescan(readingWhatIsLeftAfter: nil)
    for _ in 0..<2 {
        try await library.indexer.rescanScheduledFolders(&rescan)
        #expect(try library.labels(copy) == [nil])
        #expect(try library.item(copy).isProvisional)
        #expect(try library.missingPaths() == [original])
        #expect(try library.labels(other.new) == [.red])
    }
    if quits {
        library = try library.reopened()
        try await library.indexer.fingerprintWhatIsLeft()
        #expect(try library.labels(copy) == [nil])
    }

    try await library.indexer.fingerprintWhatIsLeft()
    #expect(try library.labels(copy) == [.red])
    #expect(try library.missingPaths().isEmpty)
}

/// Once the twin was read, a failure later is a new one, and holds up the match again.
@Test func aTwinThatWasReadMeanwhileHoldsUpItsPhotoAgain() async throws {
    let library = try await MoveLibrary.withLabeledPhoto()
    library.nas.addFile(twin, size: 197, modified: 97_000, content: "c")
    try await library.indexEverything()
    try await library.rescanAll()
    library.nas.move(original, to: copy)
    for folder in [trip, "Library/New"] { _ = try await library.rescan(folder, policy: .folderOpen) }

    try await library.check(twinIsReadable: false)
    // Now nobody can tell what is in the old place, so nothing is matched either.
    library.nas.failLookup(of: original, .permissionDenied)
    try await library.check(twinIsReadable: true)
    library.nas.failLookup(of: original, nil)
    try await library.check(twinIsReadable: false)
    #expect(try library.labels(copy) == [nil])

    try await library.check(twinIsReadable: false)
    #expect(try library.labels(copy) == [.red])
}

/// The NAS goes away during the check, and it goes on once that is back. It is still the same check, so
/// the twin holds up the match again.
@Test func aTwinThatCannotBeReadHoldsUpItsPhotoAlsoAfterAnOutage() async throws {
    let library = try await MoveLibrary.withLabeledPhoto()
    library.nas.addFile(twin, size: 197, modified: 97_000, content: "c")
    try await library.indexEverything()
    try await library.rescanAll()
    library.nas.move(original, to: copy)
    for folder in [trip, "Library/New"] { _ = try await library.rescan(folder, policy: .folderOpen) }
    library.nas.setBeforeHash { if $0 == twin { throw ContentHashingError.ioFailure(60) } }

    let start = library.clock.nowMilliseconds()
    var check = ScheduledRescan(goingOnSince: start)
    try await library.indexer.matchLeftovers(&check)
    #expect(try library.labels(copy) == [nil])
    library.nas.setConnected(false)
    await #expect(throws: IndexingError.self) { try await library.indexer.rescanScheduledFolders(&check) }
    library.nas.setConnected(true)

    check = ScheduledRescan(goingOnSince: start, with: check)
    try await library.indexer.rescanScheduledFolders(&check)
    #expect(try library.labels(copy) == [nil])

    try await library.rescanAll()
    #expect(try library.labels(copy) == [.red])
}

/// The check of its folder reads the twin, and only right after that it fails again.
@Test func aTwinThatACheckOfItsFolderReadHoldsUpItsPhotoAgain() async throws {
    let library = try await MoveLibrary.withLabeledPhoto()
    library.nas.addFile(twin, size: 197, modified: 97_000, content: "c")
    try await library.indexEverything()
    try await library.rescanAll()
    library.nas.move(original, to: copy)
    for folder in [trip, "Library/New"] { _ = try await library.rescan(folder, policy: .folderOpen) }
    try await library.check(twinIsReadable: false)

    let reads = Mutex(0)
    library.nas.setBeforeHash { name in
        if name == twin, reads.withLock({ $0 += 1; return $0 }) > 1 { throw ContentHashingError.ioFailure(60) }
    }
    var check = ScheduledRescan(ofFolders: [try library.folder(trip).id])
    try await library.indexer.rescanScheduledFolders(&check)

    #expect(reads.withLock { $0 } == 2)
    #expect(try library.labels(copy) == [nil])
}

/// The NAS says that the twin is gone, but not when it is asked once more. The others of this size
/// don't wait for it.
@Test func aTwinThatMayBeGoneHoldsUpOnlyItsPhoto() async throws {
    let library = try await MoveLibrary.withLabeledPhoto()
    let other = (old: trip + "/other.jpg", new: "Library/New/other.jpg")
    library.nas.addFile(twin, size: 197, modified: 97_000, content: "c")
    library.nas.addFile(other.old, size: 197, modified: 3_000, content: "d")
    try await library.indexEverything()
    try await library.rescanAll()
    try await library.labelAndRead(other.old)
    library.nas.move(original, to: copy)
    library.nas.move(other.old, to: other.new)
    for folder in [trip, "Library/New"] { _ = try await library.rescan(folder, policy: .folderOpen) }
    library.nas.remove(twin)
    let lookups = Mutex(0)
    library.nas.setBeforeLookup { [nas = library.nas] name in
        // The first lookup finds nothing there, and the one that has to confirm it fails.
        if name == twin, lookups.withLock({ $0 += 1; return $0 }) == 2 {
            nas.failLookup(of: twin, .ioFailure(5))
        }
    }

    try await library.indexer.fingerprintWhatIsLeft()

    #expect(try library.labels(copy) == [nil])
    #expect(try library.labels(other.new) == [.red])
}

/// What was there an hour ago says nothing about the file that the Mac still remembers now.
@Test func anEarlierLookAtAnotherFileDoesNotCount() async throws {
    let library = try await MoveLibrary.withLabeledPhoto()
    library.nas.tellFolderTimes(by: library.clock)
    try await library.takeAway(.photo)
    Unopenable.otherPhoto.put(on: library.nas)
    library.nas.addPhoto(copy, "a")
    try await library.look(.opening)
    try #require(try library.labels(copy) == [nil])

    library.clock.advance(bySeconds: 3_600)
    library.nas.remove(original)
    library.nas.addFile(original, size: 600, modified: 6_000, content: "f")
    try library.nas.cacheLookup(of: original)
    library.nas.remove(original)
    library.bringBack(.photo)
    try await library.look(.opening)

    #expect(try library.labels(copy) == [nil])
    #expect(try library.labels(original) == [.red])
}
