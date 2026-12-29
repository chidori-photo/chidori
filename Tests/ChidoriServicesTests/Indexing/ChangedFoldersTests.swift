// Covers features/app/changed-folders.feature. `FolderLookTests` has the rules, and
// `RandomLabelSafetyTests` tries them with random changes.
import Synchronization
import Testing
import ChidoriDomain
import TestSupport
@testable import ChidoriPersistence
@testable import ChidoriServices

private let minute: Int64 = 60 * 1_000
private let day: Int64 = 24 * 60 * minute

/// 12 folders with a photo each, besides the root folder and Other. All were checked a moment ago, and the
/// NAS says their times.
private struct ManyFolders {
    static let count = 12
    let library: MoveLibrary
    var nas: FakeNAS { library.nas }
    var clock: FakeClock { library.clock }

    init() async throws {
        // One read at a time, so that the folders are asked in their order.
        library = try MoveLibrary(clock: FakeClock(1_800_000_000_000), reader: NASReader(maxReads: 1))
        for number in 1...Self.count {
            let folder = Self.folder(number)
            library.nas.addFolders(folder)
            library.nas.addFile("\(folder)/a.jpg", size: 1_000 + Int64(number), modified: 1_000 * Int64(number))
        }
        library.nas.tellFolderTimes(by: library.clock)
        try await library.indexEverything()
        #expect(try await check().count == Self.count + 2, "no time is stored yet")
    }

    static func folder(_ number: Int) -> String { "Library/F\(number + 10)" }

    /// Runs a check of all folders to its end, and returns those that it listed.
    @discardableResult
    func check(isDaily: Bool = true) async throws -> [String] {
        let before = nas.listings.count
        var check = ScheduledRescan(isDaily: isDaily)
        try await library.indexer.rescanScheduledFolders(&check)
        return Array(nas.listings[before...])
    }
}

@Test func onlyChangedFoldersAreListed() async throws {
    let folders = try await ManyFolders()
    #expect(try await folders.check() == [])
    let asked = folders.nas.foldersAsked.count
    folders.nas.addFile("Library/F13/new.jpg", size: 5)
    #expect(try await folders.check() == ["Library/F13"])
    #expect(folders.nas.foldersAsked.count == asked + ManyFolders.count + 2, "each once")
    #expect(try folders.library.presentPaths("Library/F13") == ["a.jpg", "new.jpg"])
    // Its time is too new to be kept.
    #expect(try await folders.check() == ["Library/F13"])
    folders.clock.advance(by: 5 * minute)
    #expect(try await folders.check().first == "Library/F13")
    #expect(try await folders.check() == [])
}

@Test func aPhotoThatIsGoneIsFoundByTheTimeOfItsFolder() async throws {
    let folders = try await ManyFolders()
    folders.nas.remove("Library/F13/a.jpg")
    folders.nas.remove("Library/F14")
    #expect(Set(try await folders.check()) == ["Library", "Library/F13"])
    #expect(try folders.library.missingPaths() == ["Library/F13/a.jpg", "Library/F14/a.jpg"])
}

/// It can be a wrong clock, or a program that copies the time of a folder.
@Test func anEarlierTimeCountsAsAChangeToo() async throws {
    let folders = try await ManyFolders()
    folders.nas.setFolderTime(5_000, of: "Library/F13")
    #expect(try await folders.check() == ["Library/F13"])
    #expect(try await folders.check() == [])
}

@Test func aFolderWithATimeInTheFutureIsAlwaysListed() async throws {
    let folders = try await ManyFolders()
    folders.nas.setFolderTime(folders.clock.nowMilliseconds() + day, of: "Library/F13")
    for _ in 1...3 { #expect(try await folders.check() == ["Library/F13"]) }
}

@Test func everyFolderIsListedOnceAWeek() async throws {
    let folders = try await ManyFolders()
    var listed: [String] = []
    for _ in 1...6 {
        folders.clock.advance(by: day)
        let part = try await folders.check()
        // A sixth of 14.
        #expect(part.count == 3)
        listed += part
    }
    #expect(Set(listed).count == ManyFolders.count + 2)
    // After a break, a check still doesn't take hours.
    folders.clock.advance(by: 100 * day)
    #expect(try await folders.check().count == 3)
}

/// How a photo that was overwritten in place is noticed.
private enum Notice: CaseIterable { case checksOfAWeek, openingTheFolder, checkingTheFolder }

@Test(arguments: Notice.allCases)
private func aPhotoThatWasOverwrittenInPlaceIsNoticed(by notice: Notice) async throws {
    let folders = try await ManyFolders()
    let library = folders.library
    let path = "Library/F22/a.jpg"
    folders.nas.addFile(path, size: 7, modified: 9_000, content: "z")
    #expect(try await folders.check() == [])
    #expect(try library.item(path).fileSize != 7)
    switch notice {
    case .checksOfAWeek:
        for _ in 1...6 {
            folders.clock.advance(by: day)
            try await folders.check()
        }
    case .openingTheFolder:
        _ = try await library.rescan("Library/F22", policy: .folderOpen)
    case .checkingTheFolder:
        var check = ScheduledRescan(ofFolders: [try library.folder("Library/F22").id])
        try await library.indexer.rescanScheduledFolders(&check)
    }
    #expect(try library.item(path).fileSize == 7)
}

/// Opening a folder reads no fingerprints, so a check still has to look at what it found.
@Test func aFolderInWhichOpeningItFoundAChangeIsListedAgain() async throws {
    let folders = try await ManyFolders()
    let library = folders.library
    _ = try await library.rescan("Library/F13", policy: .folderOpen)
    #expect(try await folders.check() == [], "opening it changed nothing")
    folders.nas.addFile("Library/F13/a.jpg", size: 7, modified: 9_000)
    _ = try await library.rescan("Library/F13", policy: .folderOpen)
    #expect(try await folders.check() == ["Library/F13"])
    #expect(try library.item("Library/F13/a.jpg").contentFingerprint != nil)
}

private enum Moment: CaseIterable { case afterTheTime, afterTheListing }

@Test(arguments: Moment.allCases)
private func aChangeDuringTheCheckOfItsFolderIsNotLost(_ moment: Moment) async throws {
    let folders = try await ManyFolders()
    let (nas, clock) = (folders.nas, folders.clock)
    // So that the folder is listed. Its time is old enough to be kept.
    nas.setFolderTime(5_000, of: "Library/F13")
    let once = Once()
    let change: @Sendable (String) -> Void = { name in
        guard name == "Library/F13" else { return }
        once {
            clock.advance(by: 1)
            nas.addFile("Library/F13/new.jpg", size: 5)
        }
    }
    switch moment {
    // The next folder is asked once this one has answered.
    case .afterTheTime: nas.setBeforeFolderTime { if $0 == "Library/F14" { change("Library/F13") } }
    case .afterTheListing: nas.setAfterListing(change)
    }
    try await folders.check()
    nas.setBeforeFolderTime(nil)
    nas.setAfterListing(nil)
    #expect(nas.content("Library/F13/new.jpg") != nil)
    try await folders.check()
    #expect(try folders.library.presentPaths("Library/F13") == ["a.jpg", "new.jpg"])
}

/// Measured on the NAS: for up to 10 seconds, the Mac says the old time of a folder, and for up to 40 it
/// gives the old listing.
@Test(arguments: [Int64(1), 15, 39])
func anOldListingFromTheMacsCacheIsNotTakenForTheNewOne(secondsAfterTheChange: Int64) async throws {
    let folders = try await ManyFolders()
    folders.nas.cacheFolders(true)
    folders.nas.addFile("Library/F13/new.jpg", size: 5)
    folders.clock.advance(by: secondsAfterTheChange * 1_000)
    try await folders.check()
    #expect(try folders.library.presentPaths("Library/F13") == ["a.jpg"], "the listing is still the old one")
    // No other change comes, and the cache is up to date by now.
    folders.clock.advance(by: 10 * minute)
    try await folders.check()
    #expect(try folders.library.presentPaths("Library/F13") == ["a.jpg", "new.jpg"])
}

@Test(arguments: [FileSystemError.notFound, .notDirectory, .permissionDenied, .ioFailure(5)])
func aFolderThatCannotBeAskedIsListedAndNothingIsMissing(error: FileSystemError) async throws {
    let folders = try await ManyFolders()
    folders.nas.failFolderTime(of: "Library/F13", error)
    #expect(try await folders.check() == ["Library/F13"])
    #expect(try folders.library.missingPaths() == [])
    #expect(try folders.library.catalog.database.folders().allSatisfy { !$0.isMissing && $0.indexState == .indexed })
}

@Test func anOutageWhileFoldersAreAskedChangesNothing() async throws {
    let folders = try await ManyFolders()
    let nas = folders.nas
    nas.setBeforeFolderTime { if $0 == "Library/F13" { nas.setConnected(false) } }
    await #expect(throws: IndexingError.self) { try await folders.check() }
    nas.setBeforeFolderTime(nil)
    nas.setConnected(true)
    #expect(try folders.library.missingPaths() == [])
    #expect(try folders.library.catalog.database.folders().allSatisfy { !$0.isMissing && $0.indexState == .indexed })
    #expect(try await folders.check() == [])
}

@Test func aFolderInWhichSomethingCouldNotBeReadIsListedAgain() async throws {
    let folders = try await ManyFolders()
    let nas = folders.nas
    nas.addFile("Library/F13/new.jpg", size: 5)
    folders.clock.advance(by: 10 * minute)
    nas.setBeforeHash { if $0 == "Library/F13/new.jpg" { throw ContentHashingError.permissionDenied } }
    #expect(try await folders.check().first == "Library/F13")
    nas.setBeforeHash(nil)
    #expect(try await folders.check() == ["Library/F13"])
    // The photo itself is read with those that are left.
    #expect(try await folders.check() == [])
}

/// The photo still counts as present, because nobody knows whether it is gone.
@Test func aFolderInWhichSomethingCouldNotBeLookedUpIsListedAgain() async throws {
    let folders = try await ManyFolders()
    let path = "Library/F13/a.jpg"
    folders.nas.remove(path)
    folders.nas.failLookup(of: path, .permissionDenied)
    folders.clock.advance(by: 10 * minute)
    #expect(try await folders.check().first == "Library/F13")
    #expect(try !folders.library.item(path).isMissing)
    folders.nas.failLookup(of: path, nil)
    #expect(try await folders.check() == ["Library/F13"])
    #expect(try folders.library.item(path).isMissing)
}

/// Reading the photos that are left finds out that another one was saved in place of a labeled one. The
/// time of the folder doesn't show that.
@Test func aPhotoThatTurnsOutToBeAnotherFileHasItsFolderListed() async throws {
    let folders = try await ManyFolders()
    let library = folders.library
    let path = "Library/F13/a.jpg"
    try library.label(path)
    folders.nas.addFile(path, size: 7, modified: 9_000, content: "z")
    #expect(try await folders.check() == [])
    try await library.indexer.fingerprintWhatIsLeft()
    #expect(try await folders.check() == ["Library/F13"])
    #expect(try library.items(path).map(\.colorLabel) == [.red, nil])
    #expect(try library.items(path).map(\.isMissing) == [true, false])
}

/// A copy that takes long gives the folder a time only at its beginning.
@Test func aFolderWithAFileThatIsStillBeingWrittenIsListedAgain() async throws {
    let folders = try await ManyFolders()
    let path = "Library/F13/new.jpg"
    folders.nas.addFile(path, size: 5, modified: folders.clock.nowMilliseconds())
    folders.clock.advance(by: 10 * minute)
    // More of it has arrived just now.
    folders.nas.addFile(path, size: 6, modified: folders.clock.nowMilliseconds())
    #expect(try await folders.check().first == "Library/F13")
    folders.nas.addFile(path, size: 8, modified: folders.clock.nowMilliseconds() + 1_000)
    #expect(try await folders.check() == ["Library/F13"])
    #expect(try folders.library.item(path).fileSize == 8)
}

@Test func changesAreThereBeforeTheOtherFoldersAreListed() async throws {
    let folders = try await ManyFolders()
    let library = folders.library
    try await library.labelAndRead("Library/F13/a.jpg")
    let id = try library.item("Library/F13/a.jpg").id
    folders.clock.advance(by: day)
    folders.nas.move("Library/F13/a.jpg", to: "Library/F20/moved.jpg")
    let before = folders.nas.listings.count
    var check = ScheduledRescan()
    try await library.indexer.checkChangedFolders(&check)
    #expect(Set(folders.nas.listings[before...]) == ["Library/F13", "Library/F20"])
    let moved = try library.item("Library/F20/moved.jpg")
    #expect(moved.id == id && moved.colorLabel == .red)
    #expect(check.takeChanges().itemFolderIDs.contains(try library.folder("Library/F20").id))
    // The rest is the part of this day.
    try await library.indexer.rescanScheduledFolders(&check)
    #expect(folders.nas.listings.count - before == 2 + 3)
}

/// That is the longest step of a check in a big library, and an opened folder waits for it. While I open
/// one folder after the other, a check goes on many times.
@Test func aCheckThatGoesOnReadsAllFoldersFromTheCatalogOnlyOnce() async throws {
    let folders = try await ManyFolders()
    let library = folders.library
    let store = CountingStore(base: library.catalog.database)
    let indexer = makeIndexer(
        catalog: library.catalog, fileSystem: folders.nas, decoder: folders.nas.decoder,
        connection: folders.nas, contentHasher: folders.nas, clock: folders.clock, store: store)
    folders.clock.advance(by: day)
    var check = ScheduledRescan()
    try await indexer.checkChangedFolders(&check)
    let (reads, asked) = (store.foldersCallCount, folders.nas.foldersAsked.count)
    #expect(reads > 0)

    // As `ChangeChecks` goes on with it.
    try await indexer.checkChangedFolders(&check)
    #expect(store.foldersCallCount == reads)
    try await indexer.rescanScheduledFolders(&check)
    #expect(store.foldersCallCount == reads + 1)
    #expect(folders.nas.foldersAsked.count == asked)
}

/// Before, up to 50,000 of them were read before the first folder was listed.
@Test func labeledPhotosWithoutAFingerprintDoNotHoldUpTheFolders() async throws {
    let folders = try await ManyFolders()
    try folders.library.label("Library/F15/a.jpg")
    let read = ReadLog()
    folders.nas.setBeforeHash { read.add($0) }
    folders.nas.addFile("Library/F13/new.jpg", size: 5)
    try await folders.check()
    #expect(read.paths == ["Library/F13/new.jpg"])
    try await folders.library.indexer.fingerprintWhatIsLeft(hashingLimit: 1)
    #expect(read.paths.last == "Library/F15/a.jpg")
}

@Test(.timeLimit(.minutes(1)))
func sixteenFoldersAreAskedAtOnce() async throws {
    let library = try MoveLibrary(reader: NASReader())
    for number in 10..<40 { library.nas.addFolders("Library/F\(number)") }
    try await library.indexEverything()
    let gate = TestGate()
    defer { gate.open() }
    let asking = Mutex(0)
    let most = Mutex(0)
    library.nas.setBeforeFolderTime { _ in
        let count = asking.withLock { $0 += 1; return $0 }
        most.withLock { $0 = max($0, count) }
        gate.wait()
        asking.withLock { $0 -= 1 }
    }
    let check = Task { try await library.rescanAll() }
    try await waitUntil { asking.withLock { $0 } == 16 }
    gate.open()
    try await check.value
    #expect(most.withLock { $0 } == 16)
    #expect(library.nas.foldersAsked.count == 32)
}

/// Nothing shows that twins changed places, neither a listing nor the time of a folder.
@Test func labeledTwinsAreReadOnceADayAlsoInFoldersThatAreNotListed() async throws {
    let folders = try await ManyFolders()
    let library = folders.library
    let (first, second) = ("Library/F13/twin.jpg", "Library/F20/twin.jpg")
    folders.nas.addTwin(first, "b")
    folders.nas.addTwin(second, "c")
    folders.clock.advance(by: 10 * minute)
    try await folders.check()
    try await library.labelAndRead(first)
    #expect(try await folders.check() == [])
    folders.nas.addTwin(first, "c")
    folders.nas.addTwin(second, "b")

    #expect(try await folders.check(isDaily: false) == [])
    #expect(try library.item(first).colorLabel == .red)
    try await folders.check()
    #expect(try library.allItems().filter { !$0.isMissing && $0.colorLabel == .red }.map(\.path.displayPath) == [second])
}

/// Only the daily one has read all twins, so the photos that are missing by then are looked for until that.
@Test func onlyADailyCheckCountsAsComplete() async throws {
    let folders = try await ManyFolders()
    let (database, volumeID) = (folders.library.catalog.database, folders.library.catalog.root.volumeID)
    let time = try #require(try database.lastCompleteRescanAt(volumeID: volumeID))
    try await folders.check(isDaily: false)
    #expect(try database.lastCompleteRescanAt(volumeID: volumeID) == time)
    try await folders.check()
    #expect(try #require(try database.lastCompleteRescanAt(volumeID: volumeID)) > time)
}

/// The other folders were only asked since, and that is enough for them.
@Test func aFolderCanBeSafeToMoveAlthoughTheOthersWereNotListedLately() async throws {
    let folders = try await ManyFolders()
    let library = folders.library
    try await library.labelAndRead("Library/F13/a.jpg")
    try await library.indexer.fingerprintWhatIsLeft()
    let id = try library.folder("Library/F13").id
    func readiness() async throws -> MoveReadiness {
        try await CheckMoveReadiness(catalog: library.catalog.database, indexer: library.indexer, clock: library.clock)
            .execute(folderID: id)
    }
    #expect(try await readiness().isSafe)
    for _ in 1...3 {
        folders.clock.advance(by: day)
        try await folders.check()
    }
    let old = try library.catalog.database.folders().filter { ($0.lastCheckedAt ?? 0) < folders.clock.nowMilliseconds() - 2 * day }
    #expect(!old.isEmpty, "otherwise this shows nothing")
    var check = ScheduledRescan(ofFolders: [id])
    try await library.indexer.rescanScheduledFolders(&check)
    #expect(try await readiness().isSafe)

    // The folder itself has to be listed.
    folders.clock.advance(by: day)
    var look = ScheduledRescan()
    try await library.indexer.rescanScheduledFolders(&look)
    if try library.folder("Library/F13").lastCheckedAt != folders.clock.nowMilliseconds() {
        #expect(try await readiness().folders == [.unchecked: 1])
    }
    // Nobody has asked the others for two days.
    folders.clock.advance(by: 2 * day)
    #expect(try await readiness().folders[.otherUnchecked] == ManyFolders.count + 1)
}
