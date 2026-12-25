// Covers which check is due in features/app/scheduled-rescans.feature.
import Foundation
import Testing
import ChidoriDomain
@testable import ChidoriServices

private let hour: Int64 = 60 * 60 * 1_000
private let startTime: Int64 = 1_800_000_000_000

/// The names of the files that were read for a fingerprint. Some can't be read,
/// although the NAS is there.
private final class HashedFiles: @unchecked Sendable {
    private let lock = NSLock()
    private var names: [String] = []
    private var unreadable: Set<String> = []

    func setUnreadable(_ names: Set<String>) {
        lock.withLock { unreadable = names }
    }

    func read(_ path: String) throws {
        let name = String(path.split(separator: "/").last ?? "")
        let isUnreadable = lock.withLock {
            names.append(name)
            return unreadable.contains(name)
        }
        if isUnreadable {
            throw ContentHashingError.permissionDenied
        }
    }

    func takeNames() -> [String] {
        lock.withLock {
            defer { names = [] }
            return names
        }
    }
}

/// What one check did.
private struct FinishedCheck: Equatable {
    /// The folders it listed, such as "New".
    var folders: [String]
    /// The files it read for a fingerprint.
    var hashed: [String]
}

/// A library with one indexed photo, `Library/A/a.jpg`, that no check has seen yet.
private struct CheckedLibrary {
    let nas = FakeNAS()
    let clock = AdjustableClock()
    let files = HashedFiles()
    let catalog: TestCatalog
    let store: CountingStore
    let indexer: CatalogIndexer

    init() async throws {
        catalog = try makeCatalog()
        store = CountingStore(base: catalog.database)
        indexer = makeIndexer(
            catalog: catalog, fileSystem: nas, decoder: nas, connection: nas,
            contentHasher: nas, clock: clock
        )
        clock.advance(by: startTime - clock.nowMilliseconds())
        nas.setBeforeHash { [files] in try files.read($0) }
        try await index("A", ["a.jpg"])
    }

    /// What chidori has after it was opened, without any memory of earlier checks.
    func open(hashingLimit: Int = 50_000) -> ChangeChecks {
        ChangeChecks(store: store, clock: clock, hashingLimit: hashingLimit)
    }

    /// Adds a folder with these photos and indexes it.
    func index(_ name: String, _ photos: [String]) async throws {
        nas.addFolders("Library/" + name)
        for photo in photos {
            nas.addFile("Library/\(name)/\(photo)")
        }
        let folder = try catalog.database.upsertFolder(
            volumeID: catalog.root.volumeID, parentID: catalog.root.id,
            path: try RelativePath("Library/" + name), indexState: .notIndexed
        )
        _ = try queueFolders(catalog, [folder.id])
        _ = try await indexer.runNextJob()
    }

    func folder(_ name: String) throws -> Folder {
        try #require(try catalog.database.folders().first { $0.displayName == name })
    }

    var savedTime: Int64? {
        get throws { try catalog.database.lastScheduledRescanAt(volumeID: catalog.root.volumeID) }
    }

    /// Runs the check that is due and records its end, or returns nil if none is due.
    @discardableResult
    func runDueCheck(_ checks: ChangeChecks) async throws -> FinishedCheck? {
        guard var check = await checks.dueCheck() else {
            return nil
        }
        _ = files.takeNames()
        let listed = nas.listings.count
        do {
            try await indexer.rescanScheduledFolders(&check)
            await checks.recordEnd(.gotThrough(check))
        } catch IndexingError.volumeDisconnected {
            await checks.recordEnd(.lostVolume(check))
        }
        return FinishedCheck(
            folders: nas.listings.dropFirst(listed).map { String($0.split(separator: "/").last ?? "") },
            hashed: files.takeNames()
        )
    }
}

// MARK: - All folders

@Test(.timeLimit(.minutes(1)), arguments: [nil, startTime - 30 * hour])
func aNewOrRestoredCatalogIsCheckedSoonButOnlyOnce(savedTime: Int64?) async throws {
    let library = try await CheckedLibrary()
    if let savedTime {
        try library.catalog.database.recordScheduledRescan(
            volumeID: library.catalog.root.volumeID, at: savedTime, isComplete: true
        )
    }
    let checks = library.open()
    #expect(try await library.runDueCheck(checks)?.folders.contains("A") == true)
    #expect(try library.savedTime == startTime)
    #expect(await checks.dueCheck() == nil)
    library.clock.advance(by: 24 * hour - 1)
    #expect(await checks.dueCheck() == nil)
    library.clock.advance(by: 1)
    #expect(await checks.dueCheck()?.isOnlyForNewPhotos == false)
}

@Test(.timeLimit(.minutes(1)))
func withoutARootFolderNoCheckIsDue() async throws {
    let library = try await CheckedLibrary()
    let checks = ChangeChecks(store: FakeCatalog(), clock: library.clock)
    #expect(await checks.dueCheck() == nil)
}

@Test(.timeLimit(.minutes(1)))
func aCheckAtItsHashingLimitGoesOnUntilEveryPhotoHasAFingerprint() async throws {
    let library = try await CheckedLibrary()
    try await library.index("B", ["b1.jpg", "b2.jpg", "b3.jpg", "b4.jpg"])
    let checks = library.open(hashingLimit: 2)
    var counts: [Int?] = []
    for _ in 1...4 {
        counts.append(try await library.runDueCheck(checks)?.hashed.count)
    }
    #expect(counts == [2, 2, 1, nil])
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
    #expect(try await library.runDueCheck(checks)?.hashed == ["a.jpg", "new.jpg"])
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
    await checks.recordEnd(.givenUp)
    library.clock.advance(by: 24 * hour)
    #expect(try await library.runDueCheck(checks)?.hashed == ["u1.jpg", "u2.jpg"])
}

/// The saved time alone would let it wait for a day.
@Test(.timeLimit(.minutes(1)))
func aCheckThatLostTheVolumeIsDueAgainAtOnce() async throws {
    let library = try await CheckedLibrary()
    let checks = library.open()
    try await library.runDueCheck(checks)
    await checks.recordEnd(.lostVolume(ScheduledRescan()))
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
    await checks.recordEnd(.givenUp)

    // Not even for new photos.
    library.clock.advance(by: 1)
    try await library.index("New", ["new.jpg"])
    library.clock.advance(by: 24 * hour - 2)
    #expect(await checks.dueCheck() == nil)
    library.clock.advance(by: 1)
    #expect(await checks.dueCheck()?.isOnlyForNewPhotos == false)
}

/// How it ended isn't saved, and neither is a time.
@Test(.timeLimit(.minutes(1)))
func aCheckThatWasGivenUpIsDueAgainOnceIReopenChidori() async throws {
    let library = try await CheckedLibrary()
    let checks = library.open()
    await checks.recordEnd(.givenUp)
    #expect(await checks.dueCheck() == nil)
    #expect(await library.open().dueCheck()?.isOnlyForNewPhotos == false)
}

@Test(.timeLimit(.minutes(1)))
func aClockThatWasSetBackStartsOneCheck() async throws {
    let library = try await CheckedLibrary()
    let checks = library.open()
    try await library.runDueCheck(checks)
    // A folder that can't be read keeps new photos, and a last check in the future.
    library.clock.advance(by: 1)
    try await library.index("Broken", ["b.jpg"])
    library.nas.failListing(of: "Library/Broken", .permissionDenied)
    library.clock.advance(by: -1_000 * hour)
    #expect(try await library.runDueCheck(checks)?.folders.contains("A") == true)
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
    #expect(await checks.dueCheck()?.isOnlyForNewPhotos == false)
}

// MARK: - New photos

/// Nor does it count as the daily check, which comes a day after the last one.
@Test(.timeLimit(.minutes(1)), arguments: [false, true])
func aNewFolderLeadsToACheckOfThatFolderOnly(reopening: Bool) async throws {
    let library = try await CheckedLibrary()
    for number in 1...20 {
        try await library.index("Old \(number)", ["old\(number).jpg"])
    }
    var checks = library.open()
    try await library.runDueCheck(checks)
    library.clock.advance(by: hour)
    try await library.index("New", ["new.jpg"])
    if reopening {
        checks = library.open()
    }

    let check = try await library.runDueCheck(checks)
    #expect(check == FinishedCheck(folders: ["New"], hashed: ["new.jpg"]))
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
    #expect(check == FinishedCheck(folders: ["New"], hashed: ["new.jpg"]))
    #expect(await checks.dueCheck() == nil)
}

/// Only matching is left to do then, and no folder has new photos anymore.
@Test(.timeLimit(.minutes(1)))
func aLabeledPhotoThatMovedIntoANewFolderIsRecognizedSoon() async throws {
    let library = try await CheckedLibrary()
    try await library.index("Other", ["other.jpg"])
    let checks = library.open()
    try await library.runDueCheck(checks)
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

/// Quitting every day makes no difference.
@Test(.timeLimit(.minutes(1)), arguments: [false, true])
func aNewPhotoThatCannotBeReadIsTriedOnceAndThenOncePerDailyCheck(reopening: Bool) async throws {
    let library = try await CheckedLibrary()
    var checks = library.open()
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
        if reopening {
            checks = library.open()
        }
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
    #expect(done.prefix(4).allSatisfy { $0?.folders == ["New"] })
    #expect(try library.savedTime == startTime)
}

/// The daily check comes before the rest, and starts afresh.
@Test(.timeLimit(.minutes(1)))
func theDailyCheckTriesAgainWhatACheckOfNewPhotosCouldNotRead() async throws {
    let library = try await CheckedLibrary()
    let checks = library.open(hashingLimit: 2)
    try await library.runDueCheck(checks)
    library.clock.advance(by: hour)
    library.files.setUnreadable(["1.jpg", "2.jpg"])
    try await library.index("New", ["1.jpg", "2.jpg", "3.jpg"])
    #expect(try await library.runDueCheck(checks)?.hashed == ["1.jpg", "2.jpg"])

    library.clock.advance(by: 23 * hour)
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
    #expect(try await library.runDueCheck(checks)?.folders == ["New"])
    #expect(try library.folder("New").indexState == .stale)
    #expect(await checks.dueCheck() == nil)

    library.nas.failListing(of: "Library/New", nil)
    library.clock.advance(by: 23 * hour)
    #expect(try await library.runDueCheck(checks)?.hashed == ["new.jpg"])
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
    #expect(await checks.dueCheck()?.isOnlyForNewPhotos == true)

    _ = try queueFolders(library.catalog, [new.id])
    _ = try library.catalog.database.startNextIndexJob()
    _ = try library.catalog.database.interruptActiveIndexJob()
    #expect(try library.folder("New").indexState == .stale)
    #expect(await checks.dueCheck() == nil)
}

@Test(.timeLimit(.minutes(1)))
func theCatalogIsAskedForNewPhotosOnlyIfThatMatters() async throws {
    let library = try await CheckedLibrary()
    try await library.index("B", ["b.jpg"])
    let checks = library.open(hashingLimit: 1)
    // No saved time, a check that was cut short, and one that is a day old.
    try await library.runDueCheck(checks)
    try await library.runDueCheck(checks)
    library.clock.advance(by: 24 * hour)
    try await library.runDueCheck(checks)
    #expect(library.store.newPhotoReads == 0)
    await checks.recordEnd(.givenUp)
    #expect(await checks.dueCheck() == nil)
    #expect(library.store.newPhotoReads == 0)
    #expect(await library.open().dueCheck() == nil)
    #expect(library.store.newPhotoReads == 1)
}
