// Covers which check is due in features/app/scheduled-rescans.feature.
// `RunningChangeChecksTests` has the rules for running one.
import Foundation
import Testing
import ChidoriDomain
@testable import ChidoriServices

private let hour: Int64 = 60 * 60 * 1_000
private let startTime = CheckedLibrary.startTime

// MARK: - All folders

@Test(.timeLimit(.minutes(1)), arguments: [false, true])
func aNewOrRestoredCatalogIsCheckedSoonButOnlyOnce(isRestored: Bool) async throws {
    let library = try await CheckedLibrary()
    if isRestored {
        try library.catalog.database.recordScheduledRescan(
            volumeID: library.catalog.root.volumeID, at: startTime, isComplete: true
        )
        library.clock.advance(by: 30 * hour)
    }
    let checks = library.open()
    #expect(try await library.runDueCheck(checks)?.folders.contains("A") == true)
    #expect(try library.savedTime == library.clock.nowMilliseconds())
    #expect(await checks.dueCheck() == nil)
    library.clock.advance(by: 24 * hour - 1)
    #expect(await checks.dueCheck() == nil)
    library.clock.advance(by: 1)
    #expect(await checks.dueCheck()?.looksForChanges == true)
}

/// The NAS can also have another mount path the next day.
@Test(.timeLimit(.minutes(1)), arguments: [testMountPath, testMountPath + "-1"])
func aCheckIsDueEveryDayAlsoIfIQuitDaily(mountPath: String) async throws {
    let library = try await CheckedLibrary()
    try await library.runDueCheck(library.open())
    library.nas.setMountPath(mountPath)
    for hours in [Int64(1), 22] {
        library.clock.advance(by: hours * hour)
        #expect(await library.open().dueCheck() == nil)
    }
    library.clock.advance(by: 2 * hour)
    let checks = library.open()
    #expect(try await library.runDueCheck(checks)?.folders.contains("A") == true)
    library.clock.advance(by: 24 * hour - 1)
    #expect(await checks.dueCheck() == nil)
    library.clock.advance(by: 1)
    #expect(await checks.dueCheck()?.looksForChanges == true)
}

@Test(.timeLimit(.minutes(1)))
func withoutARootFolderNoCheckIsDue() async throws {
    let library = try await CheckedLibrary()
    let checks = library.open(store: FakeCatalog())
    #expect(await checks.dueCheck() == nil)
}

@Test(.timeLimit(.minutes(1)), arguments: [false, true])
func aCheckAtItsHashingLimitGoesOnUntilEveryPhotoHasAFingerprint(startedByMe: Bool) async throws {
    let library = try await CheckedLibrary()
    try await library.index("B", ["b1.jpg", "b2.jpg", "b3.jpg", "b4.jpg"])
    let checks = library.open(hashingLimit: 2)
    var counts: [Int?] = []
    if startedByMe {
        _ = library.files.takeNames()
        _ = await checks.runForUser()
        counts.append(library.files.takeNames().count)
    }
    while counts.count < 4 {
        counts.append(try await library.runDueCheck(checks)?.hashed.count)
    }
    // The changed photo in `A`, and then those that were there before.
    #expect(counts == [1, 2, 2, nil])
}

/// They come first in every pass, and would use up its limit.
@Test(.timeLimit(.minutes(1)))
func labeledPhotosThatCannotBeReadAreTriedOncePerCheck() async throws {
    let library = try await CheckedLibrary()
    try await library.index("B", ["u1.jpg", "u2.jpg"])
    let labeled = try library.catalog.database.mediaItems(inFolder: library.folder("B").id)
    _ = try library.catalog.database.setMediaItemColorLabels(labeled, label: .red)
    library.files.setUnreadable(["u1.jpg", "u2.jpg"])
    library.nas.addFile("Library/A/new.jpg")
    let checks = library.open(hashingLimit: 2)

    #expect(try await library.runDueCheck(checks)?.hashed == ["u1.jpg", "u2.jpg"])
    #expect(try await library.runDueCheck(checks)?.hashed.sorted() == ["a.jpg", "new.jpg"])
    #expect(await checks.dueCheck() == nil)

    // The next day's check tries them again.
    library.clock.advance(by: 24 * hour)
    #expect(try await library.runDueCheck(checks)?.hashed == ["u1.jpg", "u2.jpg"])
    #expect(await checks.dueCheck() == nil)

    // So does the one after a check that was given up. The new file is left over when
    // this one reaches its limit.
    library.nas.addFile("Library/A/newer.jpg")
    library.clock.advance(by: 24 * hour)
    #expect(try await library.runDueCheck(checks)?.hashed == ["u1.jpg", "u2.jpg"])
    try await library.stopACheck(checks)
    library.clock.advance(by: 24 * hour)
    #expect(try await library.runDueCheck(checks)?.hashed == ["u1.jpg", "u2.jpg"])
}

/// The saved time alone would let it wait for a day.
@Test(.timeLimit(.minutes(1)))
func aCheckThatLostTheVolumeIsDueAgainAtOnce() async throws {
    let library = try await CheckedLibrary()
    let checks = library.open()
    try await library.runDueCheck(checks)
    library.nas.setMounted(false)
    guard case .lostVolume = await checks.run(ScheduledRescan(), isAutomatic: false) else {
        Issue.record("The check didn't notice the outage")
        return
    }
    library.nas.setMounted(true)
    #expect(try library.savedTime == startTime)

    #expect(try await library.runDueCheck(checks)?.folders.contains("A") == true)
    #expect(await checks.dueCheck() == nil)
}

@Test(.timeLimit(.minutes(1)))
func afterACheckWasGivenUpNoneIsDueForADay() async throws {
    let library = try await CheckedLibrary()
    let checks = library.open()
    try await library.runDueCheck(checks)
    library.clock.advance(by: hour)
    try await library.stopACheck(checks)

    // Not even for new photos.
    library.clock.advance(by: 1)
    try await library.index("New", ["new.jpg"])
    library.clock.advance(by: 24 * hour - 2)
    #expect(await checks.dueCheck() == nil)
    library.clock.advance(by: 1)
    #expect(await checks.dueCheck()?.looksForChanges == true)
}

/// How it ended isn't saved, and neither is a time.
@Test(.timeLimit(.minutes(1)))
func aCheckThatWasGivenUpIsDueAgainOnceIReopenChidori() async throws {
    let library = try await CheckedLibrary()
    let checks = library.open()
    try await library.stopACheck(checks)
    #expect(await checks.dueCheck() == nil)
    #expect(await library.open().dueCheck()?.looksForChanges == true)
}

@Test(.timeLimit(.minutes(1)))
func aClockThatWasSetBackStartsOneCheck() async throws {
    let library = try await CheckedLibrary()
    let checks = library.open()
    try await library.runDueCheck(checks)
    // A folder that can't be read keeps a last check in the future.
    library.clock.advance(by: 1)
    try await library.index("Broken", ["b.jpg"])
    library.nas.failListing(of: "Library/Broken", .permissionDenied)
    library.clock.set(library.clock.nowMilliseconds() - 1_000 * hour)
    #expect(try await library.runDueCheck(checks)?.folders.contains("A") == true)
    #expect(try await library.runDueCheck(checks) == FinishedCheck(folders: [], hashed: ["b.jpg"]))
    for _ in 1...2 {
        library.clock.advance(by: hour)
        #expect(await checks.dueCheck() == nil)
    }
    library.clock.advance(by: 22 * hour)
    #expect(try await library.runDueCheck(checks)?.folders.contains("A") == true)
}

/// For example while the disk is full. That says nothing about the last check.
@Test(.timeLimit(.minutes(1)))
func aSavedTimeThatCannotBeReadIsReadAgainLater() async throws {
    let library = try await CheckedLibrary()
    let checks = library.open()
    library.store.failSavedTime(.storageFailure)
    #expect(await checks.dueCheck() == nil)
    library.store.failSavedTime(nil)
    #expect(await checks.dueCheck()?.looksForChanges == true)
}

// MARK: - New photos

/// Nor does it count as the daily check, which comes a day after the last one.
@Test(.timeLimit(.minutes(1)), arguments: [false, true])
func photosOfANewFolderAreReadSoonWithoutLookingAtAnyFolder(reopening: Bool) async throws {
    let library = try await CheckedLibrary()
    for number in 1...20 {
        try await library.index("Old \(number)", ["old\(number).jpg"])
    }
    var checks = library.open()
    try await library.runAllDueChecks(checks)
    library.clock.advance(by: hour)
    try await library.index("New", ["new.jpg"])
    if reopening {
        checks = library.open()
    }

    let check = try await library.runDueCheck(checks)
    #expect(check == FinishedCheck(folders: [], hashed: ["new.jpg"]))
    #expect(try library.savedTime == startTime)
    #expect(await checks.dueCheck() == nil)

    library.clock.advance(by: 23 * hour)
    let daily = try #require(try await library.runDueCheck(checks))
    #expect(daily.folders.count >= 22)
}

@Test(.timeLimit(.minutes(1)))
func aCheckOfNewPhotosThatLostTheVolumeGoesOnWithThem() async throws {
    let library = try await CheckedLibrary()
    let checks = library.open()
    try await library.runDueCheck(checks)
    library.clock.advance(by: hour)
    try await library.index("New", ["new.jpg"])
    library.nas.setConnected(false)
    try await library.runDueCheck(checks)
    library.nas.setConnected(true)

    let check = try await library.runDueCheck(checks)
    #expect(check == FinishedCheck(folders: [], hashed: ["new.jpg"]))
    #expect(await checks.dueCheck() == nil)
}

/// Only matching is left to do then, and no photo lacks a fingerprint anymore.
@Test(.timeLimit(.minutes(1)))
func aLabeledPhotoThatMovedIntoANewFolderIsRecognizedSoon() async throws {
    let library = try await CheckedLibrary()
    try await library.index("Other", ["other.jpg"])
    let checks = library.open()
    try await library.runAllDueChecks(checks)
    let database = library.catalog.database
    let item = try #require(try database.mediaItems(inFolder: library.folder("A").id).first)
    _ = try database.setMediaItemColorLabels([item], label: .green)

    library.clock.advance(by: hour)
    library.nas.remove("Library/A/a.jpg")
    try await library.index("New", ["moved.jpg"])
    // The NAS goes away before the photo's old place was looked up.
    library.nas.setBeforeLookup { [nas = library.nas] in
        if $0 == "Library/A/a.jpg" { nas.setConnected(false) }
    }
    #expect(try await library.runDueCheck(checks)?.hashed == ["moved.jpg"])
    let new = try library.folder("New")
    #expect(try database.mediaItems(inFolder: new.id).map(\.id) != [item.id])

    library.nas.setBeforeLookup(nil)
    library.nas.setConnected(true)
    #expect(try await library.runDueCheck(checks) == FinishedCheck(folders: [], hashed: []))
    let moved = try #require(try database.mediaItems(inFolder: new.id).first)
    #expect(moved.id == item.id)
    #expect(moved.colorLabel == .green)
    #expect(await checks.dueCheck() == nil)
}

/// Which ones can't be read is known only while chidori is open.
@Test(.timeLimit(.minutes(1)))
func aNewPhotoThatCannotBeReadIsTriedOnceEachTimeIOpenChidori() async throws {
    let library = try await CheckedLibrary()
    library.files.setUnreadable(["bad.jpg"])
    try await library.index("New", ["bad.jpg"])
    for _ in 1...3 {
        let checks = library.open()
        let hashed = try await library.runAllDueChecks(checks)
        #expect(hashed.count { $0 == "bad.jpg" } == 1)
        library.clock.advance(by: hour)
    }
}

@Test(.timeLimit(.minutes(1)))
func aNewPhotoThatCannotBeReadIsTriedOnceAndThenOnceAfterEachDailyCheck() async throws {
    let library = try await CheckedLibrary()
    let checks = library.open()
    try await library.runDueCheck(checks)
    library.clock.advance(by: hour)
    library.files.setUnreadable(["bad.jpg"])
    try await library.index("New", ["bad.jpg"])

    var attempts = 0
    var dailyChecks = 0
    for _ in 1...(3 * 12) {
        if let check = try await library.runDueCheck(checks) {
            attempts += check.hashed.count { $0 == "bad.jpg" }
            dailyChecks += check.folders.count { $0 == "A" }
        }
        library.clock.advance(by: 2 * hour)
    }
    // The third day isn't over yet.
    #expect(dailyChecks == 2)
    #expect(attempts == 1 + dailyChecks)
}

/// Also if more photos than the limit can't be read, and come first each time.
@Test(.timeLimit(.minutes(1)))
func manyNewPhotosGetFingerprintsWithoutWaitingForTheNextDay() async throws {
    let library = try await CheckedLibrary()
    let checks = library.open(hashingLimit: 2)
    try await library.runDueCheck(checks)
    library.clock.advance(by: hour)
    library.files.setUnreadable(["1.jpg", "2.jpg", "3.jpg"])
    try await library.index("New", (1...7).map { "\($0).jpg" })

    var done: [FinishedCheck?] = []
    for _ in 1...5 {
        done.append(try await library.runDueCheck(checks))
    }
    #expect(done.map { $0?.hashed } == [
        ["1.jpg", "2.jpg"], ["3.jpg", "4.jpg"], ["5.jpg", "6.jpg"], ["7.jpg"], nil,
    ])
    #expect(done.prefix(4).allSatisfy { $0?.folders == [] })
    #expect(try library.savedTime == startTime)
}

/// The daily check comes before the rest, and starts afresh.
@Test(.timeLimit(.minutes(1)))
func photosThatCouldNotBeReadAreTriedAgainAfterTheDailyCheck() async throws {
    let library = try await CheckedLibrary()
    let checks = library.open(hashingLimit: 2)
    try await library.runDueCheck(checks)
    library.clock.advance(by: hour)
    library.files.setUnreadable(["1.jpg", "2.jpg"])
    try await library.index("New", ["1.jpg", "2.jpg", "3.jpg"])
    #expect(try await library.runDueCheck(checks)?.hashed == ["1.jpg", "2.jpg"])

    library.clock.advance(by: 23 * hour)
    let daily = try await library.runDueCheck(checks)
    #expect(daily?.folders.contains("New") == true && daily?.hashed == [])
    #expect(try await library.runDueCheck(checks)?.hashed == ["1.jpg", "2.jpg"])
    #expect(try await library.runDueCheck(checks)?.hashed == ["3.jpg"])
}

@Test(.timeLimit(.minutes(1)))
func aNewFolderThatCannotBeReadAnymoreWaitsForTheDailyCheck() async throws {
    let library = try await CheckedLibrary()
    let checks = library.open()
    try await library.runDueCheck(checks)
    library.clock.advance(by: hour)
    try await library.index("New", ["new.jpg"])
    library.nas.failListing(of: "Library/New", .permissionDenied)
    library.files.setUnreadable(["new.jpg"])
    #expect(try await library.runDueCheck(checks) == FinishedCheck(folders: [], hashed: ["new.jpg"]))
    #expect(await checks.dueCheck() == nil)

    library.nas.failListing(of: "Library/New", nil)
    library.files.setUnreadable([])
    library.clock.advance(by: 23 * hour)
    #expect(try await library.runDueCheck(checks)?.folders.contains("New") == true)
    #expect(try await library.runDueCheck(checks)?.hashed == ["new.jpg"])
}

/// That takes about a second in a large library, every five minutes.
@Test(.timeLimit(.minutes(1)))
func theCatalogIsAskedOnceALookWhatIsLeftToReadAndOnlyIfThatMatters() async throws {
    let library = try await CheckedLibrary()
    var checks = library.open()
    func questions(_ isDue: Bool) async throws -> Int {
        let before = library.store.leftToReadCount
        #expect((await checks.dueCheck() != nil) == isDue)
        return library.store.leftToReadCount - before
    }
    // There is no saved time, and later it is a day old.
    #expect(try await questions(true) == 0)
    try await library.runDueCheck(checks)
    #expect(try await questions(false) == 1)
    #expect(try await questions(false) == 1)
    library.clock.advance(by: 24 * hour)
    #expect(try await questions(true) == 0)
    try await library.runDueCheck(checks)

    // One is enough to know that there is something, however many folders there are.
    for number in 1...60 { try await library.index("New \(number)", ["\(number).jpg"]) }
    #expect(try await questions(true) == 1)
    try await library.runDueCheck(checks)
    // It goes through 50 folders at once.
    #expect(try await questions(false) == 2)

    // Reading that lost the volume goes on in any case.
    try await library.index("Last", ["last.jpg"])
    let due = try #require(await checks.dueCheck())
    library.nas.setMounted(false)
    _ = await checks.run(due, isAutomatic: true)
    library.nas.setMounted(true)
    #expect(try await questions(true) == 0)

    // I stopped the reading, and in the end the check of all folders.
    library.files.hold("last.jpg")
    let reading = Task { [checks] in await checks.run(due, isAutomatic: true) }
    try await library.files.waitUntilHeld()
    await checks.stop(.onlyReading)
    library.files.release()
    _ = await reading.value
    #expect(try await questions(false) == 0)
    checks = library.open()
    try await library.stopACheck(checks)
    #expect(try await questions(false) == 0)
}

/// A paused job reads every file of its folders again, so they are left to it.
@Test(.timeLimit(.minutes(1)))
func newPhotosThatWaitForAPausedJobMakeNoCheckDue() async throws {
    let library = try await CheckedLibrary()
    let checks = library.open()
    try await library.runDueCheck(checks)
    library.clock.advance(by: hour)
    try await library.index("New", ["new.jpg"])
    let new = try library.catalog.database.markFolderStale(folderID: library.folder("New").id)
    #expect(await checks.dueCheck()?.looksForChanges == false)

    _ = try queueFolders(library.catalog, [new.id])
    _ = try library.catalog.database.startNextIndexJob()
    _ = try library.catalog.database.interruptActiveIndexJob()
    #expect(try library.folder("New").indexState == .stale)
    #expect(await checks.dueCheck() == nil)
}
