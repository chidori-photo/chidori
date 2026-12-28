// Covers what a check of chosen folders finds and which photos labels follow in
// features/app/check-folder.feature. `ChosenFolderTurnsTests` has the rules for running one.
import GRDB
import Testing
import ChidoriDomain
@testable import ChidoriServices
@testable import ChidoriPersistence

/// The folder `Trip` with `A` and `B` inside, and `Elsewhere` beside it, all indexed and read. The
/// photos are named after their contents.
private struct Trip {
    let library: MoveLibrary

    static let a = "Library/Trip/A/a.jpg"
    static let b = "Library/Trip/B/b.jpg"
    static let e = "Library/Elsewhere/e.jpg"

    init(labeled paths: String..., reader: NASReader = NASReader()) async throws {
        library = try MoveLibrary(reader: reader)
        nas.addFolders("Library/Trip", "Library/Trip/A", "Library/Trip/B", "Library/Elsewhere")
        nas.addPhoto(Self.a, "a")
        nas.addPhoto(Self.b, "b")
        nas.addPhoto(Self.e, "e")
        try await library.indexEverything()
        try await library.rescanAll()
        for path in paths {
            try await library.labelAndRead(path)
        }
        library.clock.advance(by: 1_000)
    }

    var nas: FakeNAS { library.nas }

    func newCheck(_ paths: String..., limit: Int = 50_000) throws -> ScheduledRescan {
        ScheduledRescan(ofFolders: try paths.map { try library.folder("Library/" + $0).id }, hashingLimit: limit)
    }

    /// Checks `Trip` or these folders, and returns what it found and which folders it listed.
    @discardableResult
    func check(_ paths: String...) async throws -> (report: FolderCheckReport, listed: [String]) {
        let folderIDs = try (paths.isEmpty ? ["Trip"] : paths).map { try library.folder("Library/" + $0).id }
        var rescan = ScheduledRescan(ofFolders: folderIDs)
        let count = nas.listings.count
        try await library.indexer.rescanScheduledFolders(&rescan)
        return (try #require(rescan.folderReport), nas.listings.dropFirst(count).sorted())
    }

    /// Opens a folder, which reads no fingerprints of new photos.
    func open(_ path: String) async throws {
        _ = try await library.rescan("Library/" + path, policy: .folderOpen)
    }

    func isCheckedBefore(_ path: String, _ other: String) throws -> Bool {
        let times = try [path, other].map { try #require(try library.folder("Library/" + $0).lastCheckedAt) }
        return times[0] < times[1]
    }

    /// The same library after quitting, which forgets what was opened.
    init(reopening old: Trip) throws { library = try old.library.reopened() }

    func item(id: Int64) throws -> MediaItem {
        try #require(try library.catalog.database.mediaItems(ids: [id]).first)
    }

    /// The paths of all items with a label, also of missing ones.
    func labeledPaths() throws -> [String] {
        try library.allItems().filter { $0.colorLabel != nil }.map(\.path.displayPath).sorted()
    }
}

/// Unless `mayHaveMovedAway` is given, that is true only if single photos are missing.
private func report(
    _ report: FolderCheckReport, has counts: [WritableKeyPath<FolderCheckReport, Int>: Int],
    missing: [Folder] = [],
    mayHaveMovedAway: Bool? = nil,
    unreadable: [Int64] = [],
    sourceLocation: SourceLocation = #_sourceLocation
) {
    var expected = FolderCheckReport(folderIDs: report.folderIDs, checkedFolderCount: report.checkedFolderCount)
    for (path, count) in counts { expected[keyPath: path] = count }
    expected.missingFolders = missing
    expected.mayHaveMovedAway = mayHaveMovedAway ?? (counts[\.missingCount] != nil)
    expected.unreadableFolderIDs = unreadable
    #expect(report == expected, sourceLocation: sourceLocation)
}

// MARK: - What is checked

@Test func onlyTheChosenFoldersAndWhatIsInsideThemAreChecked() async throws {
    let trip = try await Trip()
    // Another missing folder that is back is left to the check of all folders.
    trip.nas.addFolders("Library/Gone")
    try await trip.library.rescanAll()
    trip.nas.remove("Library/Gone")
    try await trip.library.rescanAll()
    trip.nas.addFolders("Library/Gone")
    let elsewhere = try trip.library.folder("Library/Elsewhere")
    trip.nas.addFolders("Library/Trip/New")
    for (number, folder) in ["Trip", "Trip/A", "Trip/B", "Elsewhere"].enumerated() {
        trip.nas.addFile("Library/\(folder)/new.jpg", size: 700 + Int64(number))
    }
    trip.nas.remove(Trip.b)
    trip.nas.remove(Trip.e)

    let found = try await trip.check()
    #expect(found.listed == ["Library/Trip", "Library/Trip/A", "Library/Trip/B"])
    #expect(found.report.checkedFolderCount == 3)
    report(found.report, has: [\.newCount: 3, \.missingCount: 1, \.newFolderCount: 1])
    #expect(try trip.library.presentPaths("Library/Trip/B") == ["new.jpg"])
    #expect(try trip.library.presentPaths("Library/Elsewhere") == ["e.jpg"])
    #expect(try trip.library.folder("Library/Elsewhere") == elsewhere)
    #expect(try trip.library.folder("Library/Gone").isMissing)
    #expect(try trip.library.folder("Library/Trip/New").indexState == .notIndexed)
    #expect(try trip.library.folder("Library/Trip/A").lastCheckedAt == trip.library.clock.nowMilliseconds())
}

@Test func aFolderThatIsNotIndexedStaysAsItIs() async throws {
    let trip = try await Trip()
    trip.nas.addFolders("Library/Trip/New")
    trip.nas.addFile("Library/Trip/New/new.jpg", size: 700)
    try await trip.check()
    let new = try trip.library.folder("Library/Trip/New")

    let found = try await trip.check("Trip/New")
    #expect(found.listed.isEmpty)
    #expect(found.report == FolderCheckReport(folderIDs: [new.id], checkedFolderCount: 0))
    #expect(try trip.library.folder("Library/Trip/New") == new)
}

@Test func aMissingFolderInsideIsLookedForAgain() async throws {
    let trip = try await Trip(labeled: Trip.a)
    trip.nas.move("Library/Trip/A", to: "Library/away")
    var found = try await trip.check()
    report(found.report, has: [\.missingFolderCount: 1], mayHaveMovedAway: true)
    #expect(found.report.checkedFolderCount == 2)
    #expect(try trip.library.item(Trip.a).isMissing)
    // It isn't news anymore.
    report(try await trip.check().report, has: [:])

    trip.nas.move("Library/away", to: "Library/Trip/A")
    found = try await trip.check("Trip/A")
    report(found.report, has: [\.returnedFolderCount: 1, \.returnedCount: 1])
    let item = try trip.library.item(Trip.a)
    #expect(!item.isMissing && item.colorLabel == .red)
}

/// Nobody can look at it, so it doesn't count. It is gone whether that is news or not, and also if the
/// folder above it was chosen too.
@Test func aChosenFolderThatIsGoneItselfIsNamed() async throws {
    let trip = try await Trip()
    trip.nas.remove("Library/Trip/A")
    for _ in 1...2 {
        let found = try await trip.check("Trip/A").report
        report(found, has: [:], missing: [try trip.library.folder("Library/Trip/A")], mayHaveMovedAway: true)
        #expect(found.checkedFolderCount == 0)
    }
    trip.nas.remove("Library/Trip/B")
    let both = try await trip.check("Trip", "Trip/B").report
    report(both, has: [:], missing: [try trip.library.folder("Library/Trip/B")], mayHaveMovedAway: true)
    #expect(both.checkedFolderCount == 1)
}

/// The folder checked longest ago is looked at first, and that can be one inside.
@Test func aFolderInsideOneThatIsGoneIsNotCountedToo() async throws {
    let trip = try await Trip()
    trip.nas.addFolders("Library/Trip/A/Deep")
    trip.nas.addPhoto("Library/Trip/A/Deep/d.jpg", "d")
    try await trip.library.indexEverything()
    try await trip.library.rescanAll()
    // Its own check leaves the ones inside it for later.
    trip.library.clock.advance(by: 1_000)
    _ = try await trip.library.rescan("Library/Trip/A")
    try #require(try trip.isCheckedBefore("Trip/A/Deep", "Trip/A"))
    trip.nas.remove("Library/Trip/A")
    let found = try await trip.check("Trip/A")
    report(found.report, has: [:], missing: [try trip.library.folder("Library/Trip/A")], mayHaveMovedAway: true)
}

@Test func aFolderInsideAnotherThatWentMissingIsNotCountedToo() async throws {
    let trip = try await Trip()
    trip.nas.addFolders("Library/Trip/A/Deep", "Library/Trip/A/Deep/Deeper")
    trip.nas.addPhoto("Library/Trip/A/Deep/Deeper/d.jpg", "d")
    try await trip.library.indexEverything()
    try await trip.library.rescanAll()
    trip.library.clock.advance(by: 1_000)
    _ = try await trip.library.rescan("Library/Trip/A")
    _ = try await trip.library.rescan("Library/Trip/A/Deep")
    try #require(try trip.isCheckedBefore("Trip/A/Deep/Deeper", "Trip/A/Deep"))
    trip.nas.remove("Library/Trip/A/Deep")
    let found = try await trip.check("Trip/A")
    report(found.report, has: [\.missingFolderCount: 1], mayHaveMovedAway: true)
}

/// Another folder can only have photos that are still missing, also those deeper inside.
@Test(arguments: [false, true])
func aMissingFolderWhosePhotosWereAllFoundLeavesNothingToLookFor(hasPhotoInside: Bool) async throws {
    let trip = try await Trip()
    if hasPhotoInside {
        trip.nas.addFolders("Library/Trip/A/Deep")
        trip.nas.addPhoto("Library/Trip/A/Deep/d.jpg", "d")
        try await trip.library.indexEverything()
        try await trip.library.rescanAll()
    }
    trip.nas.move(Trip.a, to: "Library/Trip/B/a.jpg")
    trip.nas.remove("Library/Trip/A")
    report(
        try await trip.check().report, has: [\.movedCount: 1, \.missingFolderCount: 1],
        mayHaveMovedAway: hasPhotoInside
    )
}

@Test func whatCouldNotBeCheckedIsReported() async throws {
    let trip = try await Trip()
    let job = try queueFolders(trip.library.catalog, [try trip.library.folder("Library/Trip/B").id])
    #expect(job.status == .queued)
    trip.nas.failListing(of: "Library/Trip/A", .permissionDenied)
    let found = try await trip.check()
    let a = try trip.library.folder("Library/Trip/A").id
    report(found.report, has: [\.waitingFolderCount: 1], unreadable: [a])
    // Nobody looked at A, so it doesn't count, and there can be changes in it.
    #expect(found.report.checkedFolderCount == 1)
    let alone = try await trip.check("Trip/A").report
    report(alone, has: [:], unreadable: [a])
    #expect(alone.checkedFolderCount == 0)
    #expect(!found.listed.contains("Library/Trip/B"))
}

/// The next check of all folders is due when it was, and still looks for missing photos.
@Test func aCheckOfChosenFoldersDoesNotCountAsTheDailyOne() async throws {
    let trip = try await Trip(labeled: Trip.a)
    func times() throws -> [Int64?] {
        try trip.library.catalog.database.read { db in
            let row = try #require(try Row.fetchOne(
                db, sql: "SELECT last_rescan_at, last_full_rescan_at FROM volumes"))
            return [row["last_rescan_at"], row["last_full_rescan_at"]]
        }
    }
    let before = try times()
    #expect(before.allSatisfy { $0 != nil })
    trip.nas.remove(Trip.a)
    try await trip.check()
    #expect(try trip.library.item(Trip.a).isMissing)
    #expect(try times() == before)
}

/// A file can be saved before the check makes way, and the rest of its folder after that. That takes one
/// read at a time: otherwise, `1.jpg` may be read but not saved yet while `2.jpg` is held.
@Test func whatIsFoundIsCountedOnceAlthoughTheCheckMakesWay() async throws {
    let trip = try await Trip(reader: NASReader(maxReads: 1))
    trip.nas.addFile("Library/Trip/A/1.jpg", size: 701)
    trip.nas.addFile("Library/Trip/A/2.jpg", size: 702)
    trip.nas.remove(Trip.b)
    var rescan = try trip.newCheck("Trip")
    let gate = TestGate()
    let isHeld = TestFlag()
    trip.nas.setBeforeHash { path in
        guard path.hasSuffix("2.jpg"), !isHeld.hasBeenSet else { return }
        isHeld.set()
        gate.wait()
    }
    let part = Task { [rescan] in
        var rescan = rescan
        await #expect(throws: CancellationError.self) {
            try await trip.library.indexer.rescanScheduledFolders(&rescan)
        }
        return rescan
    }
    try await waitUntil { isHeld.hasBeenSet }
    part.cancel()
    gate.open()
    rescan = await part.value
    #expect(try trip.library.presentPaths("Library/Trip/A").contains("1.jpg"))

    try await trip.library.indexer.rescanScheduledFolders(&rescan)
    report(try #require(rescan.folderReport), has: [\.newCount: 2, \.missingCount: 1])
}

// MARK: - Labels follow photos

@Test func labelsFollowPhotosThatMovedInsideTheFolder() async throws {
    let trip = try await Trip(labeled: Trip.a)
    try trip.library.label(Trip.b, .green)
    trip.nas.addPhoto("Library/Trip/A/c.jpg", "c")
    try await trip.check()
    try await trip.library.labelAndRead("Library/Trip/A/c.jpg")
    let ids = try [Trip.a, Trip.b, "Library/Trip/A/c.jpg"].map { try trip.library.item($0).id }

    // a and b swap places and names, and c only moves.
    trip.nas.move(Trip.a, to: "Library/swap.jpg")
    trip.nas.move(Trip.b, to: Trip.a)
    trip.nas.move("Library/swap.jpg", to: Trip.b)
    trip.nas.move("Library/Trip/A/c.jpg", to: "Library/Trip/B/c.jpg")
    let found = try await trip.check()
    report(found.report, has: [\.movedCount: 3])
    #expect(try ids.map { try trip.item(id: $0).path.displayPath } == [Trip.b, Trip.a, "Library/Trip/B/c.jpg"])
    #expect(try ids.map { try trip.item(id: $0).colorLabel } == [.red, .green, .red])
    #expect(try trip.library.missingPaths().isEmpty)
}

@Test(arguments: [false, true])
func aLabelFollowsAPhotoIntoTheFolder(isOpenedBefore: Bool) async throws {
    let trip = try await Trip(labeled: Trip.e)
    let id = try trip.library.item(Trip.e).id
    trip.nas.move(Trip.e, to: "Library/Trip/A/e.jpg")
    if isOpenedBefore { try await trip.open("Trip/A") }

    let found = try await trip.check()
    #expect(!found.listed.contains("Library/Elsewhere"))
    report(found.report, has: [\.movedCount: 1])
    let item = try trip.item(id: id)
    #expect(item.path.displayPath == "Library/Trip/A/e.jpg" && !item.isMissing && item.colorLabel == .red)
    #expect(try trip.library.items(Trip.e).isEmpty)
}

/// The unread one could be the same photo, so it has to be read before anything is decided.
@Test func anUnreadPhotoElsewhereDoesNotKeepALabelFromFollowing() async throws {
    let trip = try await Trip(labeled: Trip.e)
    let id = try trip.library.item(Trip.e).id
    trip.nas.addFile("Library/Other/unread.jpg", size: try trip.item(id: id).fileSize, modified: 9_000, content: "f")
    try await trip.open("Other")
    let reopened = try Trip(reopening: trip)
    trip.nas.move(Trip.e, to: "Library/Trip/A/e.jpg")
    report(try await reopened.check().report, has: [\.movedCount: 1])
    #expect(try reopened.item(id: id).path.displayPath == "Library/Trip/A/e.jpg")
}

/// Nobody can tell yet whether it was deleted. So its item keeps everything until the other folder is
/// checked, whoever does that.
@Test(arguments: ["Elsewhere", nil])
func aPhotoThatLeftTheFolderWaitsForItsNewPlace(nextCheck: String?) async throws {
    let trip = try await Trip(labeled: Trip.a)
    let id = try trip.library.item(Trip.a).id
    trip.nas.move(Trip.a, to: "Library/Elsewhere/a.jpg")
    // Another photo takes its name.
    trip.nas.addPhoto(Trip.a, "f")

    report(try await trip.check().report, has: [\.newCount: 1, \.missingCount: 1])
    var item = try trip.item(id: id)
    #expect(item.isMissing && item.colorLabel == .red && item.path.displayPath == Trip.a)
    #expect(try trip.labeledPaths() == [Trip.a])
    #expect(try trip.library.items(Trip.a).filter { !$0.isMissing }.map(\.colorLabel) == [nil])

    if let nextCheck {
        // It was missing before this check, so what the last message said was enough.
        report(try await trip.check(nextCheck).report, has: [\.movedCount: 1])
    } else { try await trip.library.rescanAll() }
    item = try trip.item(id: id)
    #expect(item.path.displayPath == "Library/Elsewhere/a.jpg" && !item.isMissing && item.colorLabel == .red)
    #expect(try trip.labeledPaths() == ["Library/Elsewhere/a.jpg"])
}

/// Its new item was saved without a fingerprint, also before chidori was reopened. With another time, it
/// isn't a twin of the missing one, and only their size is the same.
@Test(arguments: [false, true])
func aPhotoThatLeftTheFolderIsFoundIfItsNewPlaceIsKnown(hasNewTime: Bool) async throws {
    var trip = try await Trip(labeled: Trip.a)
    let id = try trip.library.item(Trip.a).id
    trip.nas.move(Trip.a, to: "Library/Elsewhere/a.jpg")
    if hasNewTime {
        trip.nas.addFile("Library/Elsewhere/a.jpg", size: try trip.item(id: id).fileSize, modified: 5_000, content: "a")
    }
    try await trip.open("Elsewhere")
    trip = try Trip(reopening: trip)

    let found = try await trip.check()
    #expect(!found.listed.contains("Library/Elsewhere"))
    report(found.report, has: [\.movedCount: 1])
    let item = try trip.item(id: id)
    #expect(item.path.displayPath == "Library/Elsewhere/a.jpg" && !item.isMissing && item.colorLabel == .red)
}

/// Nothing in a listing shows that the photo is there, and the folder isn't even listed.
@Test(arguments: [false, true])
func aPhotoInThePlaceOfATwinElsewhereIsFound(isOpenedBefore: Bool) async throws {
    let trip = try await Trip()
    trip.nas.addTwin("Library/Trip/A/r.jpg", "c")
    trip.nas.addTwin("Library/Elsewhere/t.jpg", "d")
    try await trip.library.rescanAll()
    try await trip.library.labelAndRead("Library/Trip/A/r.jpg")
    let id = try trip.library.item("Library/Trip/A/r.jpg").id
    trip.library.clock.advance(by: 1_000)
    try await trip.library.rescanAll()

    trip.nas.move("Library/Trip/A/r.jpg", to: "Library/Elsewhere/t.jpg")
    if isOpenedBefore { try await trip.open("Trip/A") }
    try await trip.check()
    let item = try trip.item(id: id)
    #expect(item.path.displayPath == "Library/Elsewhere/t.jpg" && !item.isMissing && item.colorLabel == .red)
    #expect(try trip.labeledPaths() == ["Library/Elsewhere/t.jpg"])
}

/// The labeled photo left, and there is a copy of it in the folder. Without the unread photos, the
/// copy would get the label, although one of them can be the photo itself.
@Test(.timeLimit(.minutes(1)))
func unreadPhotosElsewhereHoldUpALabel() async throws {
    let trip = try await Trip(labeled: Trip.a)
    trip.nas.addFolders("Library/Raw")
    let size = 100 + Int64(try #require(Character("a").asciiValue))
    trip.nas.move(Trip.a, to: "Library/Raw/0.jpg")
    for number in 1...1_000 {
        trip.nas.addFile("Library/Raw/\(number).jpg", size: size, modified: Int64(number) * 1_000 + 500_000, content: "f")
    }
    let raw = try trip.library.catalog.database.upsertFolder(
        volumeID: trip.library.catalog.root.volumeID, parentID: trip.library.catalog.root.id,
        path: try RelativePath("Library/Raw"), foundBy: .other
    )
    _ = try queueFolders(trip.library.catalog, [raw.id])
    _ = try await trip.library.indexer.runNextJob()
    trip.nas.addPhoto("Library/Trip/B/copy.jpg", "a")

    report(try await trip.check().report, has: [\.newCount: 1, \.missingCount: 1])
    #expect(try trip.labeledPaths() == [Trip.a])
    #expect(try trip.library.item(Trip.a).isMissing)
    // Reading them would take minutes. Only the one with the same time as the missing photo was read.
    #expect(try trip.library.catalog.database.itemIDsWithoutFingerprint(inFolders: [raw.id]).count == 1_000)

    // Once all are read, there are two that could be the photo, so it stays with neither.
    var rest = ScheduledRescan(readingWhatIsLeftAfter: nil)
    try await trip.library.indexer.rescanScheduledFolders(&rest)
    #expect(try trip.labeledPaths() == [Trip.a])
}

/// Without a check of the old place, a photo that is still there would lose its label to a copy.
@Test func aCopyInTheFolderDoesNotTakeTheLabelOfAPhotoElsewhere() async throws {
    let trip = try await Trip(labeled: Trip.e)
    trip.nas.addPhoto("Library/Trip/A/copy.jpg", "e")
    report(try await trip.check().report, has: [\.newCount: 1])
    #expect(try trip.labeledPaths() == [Trip.e])
    #expect(try !trip.library.item(Trip.e).isMissing)
}

/// The photo was away for a while, alone or with its folder, and nothing has looked there since. It
/// isn't in a chosen folder, so the message says nothing about it.
@Test(arguments: [Trip.e, "Library/Elsewhere"])
private func aCopyInTheFolderDoesNotTakeTheLabelOfAPhotoThatIsBackElsewhere(whatWasAway: String) async throws {
    let trip = try await Trip(labeled: Trip.e)
    trip.nas.move(whatWasAway, to: "away")
    try await trip.library.rescanAll()
    #expect(try trip.library.item(Trip.e).isMissing)
    trip.nas.move("away", to: whatWasAway)
    trip.nas.addPhoto("Library/Trip/A/copy.jpg", "e")

    let found = try await trip.check().report
    report(found, has: [\.newCount: 1])
    #expect(found.checkedFolderCount == 3)
    #expect(try trip.labeledPaths() == [Trip.e])
    #expect(try !trip.library.item(Trip.e).isMissing)
    // The check of all folders has nothing to correct.
    try await trip.library.rescanAll()
    #expect(try trip.labeledPaths() == [Trip.e])
    #expect(try trip.library.missingPaths().isEmpty)
}

/// It was gone when its folder was listed, and is back right before the copy would get its label.
@Test func aPhotoThatComesBackDuringTheCheckIsNoNews() async throws {
    let trip = try await Trip(labeled: Trip.a)
    trip.nas.remove(Trip.a)
    trip.nas.addPhoto("Library/Trip/B/copy.jpg", "a")
    trip.nas.setAfterListing { [nas = trip.nas] folder in
        if folder.hasSuffix("Trip/B") { nas.addPhoto(Trip.a, "a") }
    }
    report(try await trip.check().report, has: [\.newCount: 1])
    #expect(try trip.labeledPaths() == [Trip.a])
    #expect(try trip.library.missingPaths().isEmpty)
}

/// It was there when its folder was listed. Two files can be the photo then, so nothing is recognized.
@Test func aPhotoThatGoesAwayDuringTheCheckIsMissing() async throws {
    let trip = try await Trip(labeled: Trip.a)
    for number in 1...2 { trip.nas.addPhoto("Library/Trip/B/\(number).jpg", "a") }
    trip.nas.setAfterListing { [nas = trip.nas] folder in
        if folder.hasSuffix("Trip/B") { nas.remove(Trip.a) }
    }
    report(try await trip.check().report, has: [\.newCount: 2, \.missingCount: 1])
    #expect(try trip.labeledPaths() == [Trip.a])
}

/// Every check compares the whole library, but the message is about the chosen folders.
@Test func aPhotoThatMovedBetweenOtherFoldersIsNotCounted() async throws {
    let trip = try await Trip()
    let id = try trip.library.item(Trip.e).id
    trip.nas.move(Trip.e, to: "Library/Other/e.jpg")
    try await trip.open("Elsewhere")
    try await trip.open("Other")
    try await trip.library.labelAndRead("Library/Other/e.jpg")
    report(try await trip.check().report, has: [:])
    #expect(try trip.item(id: id).path.displayPath == "Library/Other/e.jpg")
}

/// Its time differs by less than a second, so only its fingerprint can tell that it is the same photo.
@Test func aPhotoThatIsOnlyReadToBeSureIsNoChange() async throws {
    let trip = try await Trip(labeled: Trip.a)
    let item = try trip.library.item(Trip.a)
    trip.nas.addFile(Trip.a, size: item.fileSize, modified: item.modifiedAt + 1, content: "a")
    report(try await trip.check().report, has: [:])
    // It was read.
    #expect(try trip.library.item(Trip.a).modifiedAt == item.modifiedAt + 1)
}

/// Accepted (decision 0017, "Chosen folders"). Both files have the same bytes, so this looks like a
/// photo that moved inside the folder. That the folder `Elsewhere` is indexed doesn't help: nobody has
/// looked at it since the photo moved there. A check of all folders sees both places. Checking the
/// other folder afterwards doesn't move the label back, so the message doesn't suggest it.
@Test(arguments: [false, true])
func aCopyInTheFolderGetsTheLabelOfAPhotoThatMovedElsewhere(areAllChecked: Bool) async throws {
    let trip = try await Trip(labeled: Trip.a)
    trip.nas.move(Trip.a, to: "Library/Elsewhere/a.jpg")
    trip.nas.addPhoto("Library/Trip/B/copy.jpg", "a")
    guard !areAllChecked else {
        try await trip.library.rescanAll()
        #expect(try trip.labeledPaths() == [Trip.a])
        #expect(try trip.library.item(Trip.a).isMissing)
        return
    }
    report(try await trip.check().report, has: [\.movedCount: 1])
    #expect(try trip.labeledPaths() == ["Library/Trip/B/copy.jpg"])

    // The label is on one of the two for good.
    try await trip.library.rescanAll()
    #expect(try trip.labeledPaths() == ["Library/Trip/B/copy.jpg"])
    #expect(try trip.library.item("Library/Elsewhere/a.jpg").colorLabel == nil)
}

/// Two labeled twins: one moved into the folder, and the other one from there into its place.
/// Only a fingerprint shows that.
@Test func aPhotoWhosePlaceATwinTookWentMissingToo() async throws {
    let trip = try await Trip()
    trip.nas.addTwin("Library/Trip/A/r.jpg", "c")
    trip.nas.addTwin("Library/Elsewhere/t.jpg", "d")
    try await trip.library.rescanAll()
    try await trip.library.labelAndRead("Library/Trip/A/r.jpg")
    try await trip.library.labelAndRead("Library/Elsewhere/t.jpg")
    trip.library.clock.advance(by: 1_000)
    try await trip.library.rescanAll()

    trip.nas.move("Library/Elsewhere/t.jpg", to: "Library/Trip/B/t.jpg")
    trip.nas.move("Library/Trip/A/r.jpg", to: "Library/Elsewhere/t.jpg")
    report(try await trip.check().report, has: [\.movedCount: 2])
    #expect(try trip.labeledPaths() == ["Library/Elsewhere/t.jpg", "Library/Trip/B/t.jpg"])
}

/// The old place is looked up after the folder was listed, and another photo has taken it since. That
/// one is new, and not the labeled one changed.
@Test func aPhotoThatTakesAPlaceDuringTheCheckIsNew() async throws {
    let trip = try await Trip(labeled: Trip.b)
    trip.nas.addPhoto("Library/Trip/A/b.jpg", "b")
    trip.nas.setAfterListing { [nas = trip.nas] folder in
        if folder.hasSuffix("Trip/B") { nas.addPhoto(Trip.b, "g") }
    }
    report(try await trip.check().report, has: [\.newCount: 1, \.movedCount: 1])
    #expect(try trip.labeledPaths() == ["Library/Trip/A/b.jpg"])
}

/// The daily check still looks for the photo everywhere. Each check of a folder would otherwise read
/// the same twins again, because it doesn't count as that one.
@Test func twinsAreOnlyReadForPhotosThatAreMissingInTheFolder() async throws {
    let trip = try await Trip()
    trip.nas.addTwin("Library/Trip/A/r.jpg", "c")
    trip.nas.addTwin("Library/Elsewhere/t.jpg", "d")
    try await trip.library.rescanAll()
    try await trip.library.labelAndRead("Library/Trip/A/r.jpg")
    trip.library.clock.advance(by: 1_000)
    try await trip.library.rescanAll()
    trip.nas.remove("Library/Trip/A/r.jpg")
    let files = HashedFiles()
    trip.nas.setBeforeHash { try files.read($0) }

    report(try await trip.check("Trip/A").report, has: [\.missingCount: 1])
    #expect(files.takeNames() == ["t.jpg"])
    // The photo is missing, but not in this folder.
    report(try await trip.check("Trip/B").report, has: [:])
    #expect(files.takeNames().isEmpty)
    // It can be in the place of the twin by now, and this is its folder.
    try await trip.check("Trip/A")
    #expect(files.takeNames() == ["t.jpg"])
    try await trip.library.rescanAll()
    #expect(files.takeNames() == ["t.jpg"])
}

@Test func anOutageMarksNothingMissing() async throws {
    let trip = try await Trip(labeled: Trip.a)
    trip.nas.setAfterListing { [nas = trip.nas] _ in nas.setConnected(false) }
    trip.nas.remove(Trip.a)
    var rescan = try trip.newCheck("Trip")
    await #expect(throws: IndexingError.self) {
        try await trip.library.indexer.rescanScheduledFolders(&rescan)
    }
    #expect(try trip.library.missingPaths().isEmpty)
    #expect(try trip.library.catalog.database.folders().allSatisfy { $0.indexState == .indexed && !$0.isMissing })

    trip.nas.setAfterListing(nil)
    trip.nas.setConnected(true)
    try await trip.library.indexer.rescanScheduledFolders(&rescan)
    report(try #require(rescan.folderReport), has: [\.missingCount: 1])
}

// MARK: - The folder that a check of all folders begins with

@Test(arguments: [false, true])
func aCheckOfAllFoldersBeginsWithTheFolderThatIsOpen(includesSubfolders: Bool) async throws {
    let trip = try await Trip()
    // They were checked last, so it would be their turn at the end.
    trip.library.clock.advance(by: 1)
    try await trip.check()
    let open = try trip.library.folder("Library/Trip")
    var rescan = ScheduledRescan(
        beginningWith: FirstFolder(id: open.id, includesSubfolders: includesSubfolders)
    )
    let count = trip.nas.listings.count
    try await trip.library.indexer.rescanScheduledFolders(&rescan)
    let listed = Array(trip.nas.listings.dropFirst(count))
    #expect(listed.count == 6)
    #expect(listed.first == "Library/Trip")
    let inside = Set(["Library/Trip/A", "Library/Trip/B"])
    #expect(Set(includesSubfolders ? listed[1...2] : listed.suffix(2)) == inside)
}
