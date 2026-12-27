// Covers what follows after opening a folder with new photos in
// features/app/scheduled-rescans.feature.
import GRDB
import Testing
import ChidoriDomain
@testable import ChidoriPersistence
@testable import ChidoriServices

private let hour: Int64 = 60 * 60 * 1_000

/// The folders `A` with a red photo, `B` with a green one and `Later`, all read once.
private struct Library {
    let checked: CheckedLibrary
    let checks: ChangeChecks
    let red: Int64
    let green: Int64

    var nas: FakeNAS { checked.nas }
    var files: HashedFiles { checked.files }

    /// Without `isChecked`, no check of all folders has ever finished.
    init(isChecked: Bool = true) async throws {
        // The closure below can't use `self` before all of its properties are set.
        let checked = try await CheckedLibrary()
        self.checked = checked
        checks = checked.open()
        let database = checked.catalog.database
        for name in ["B", "Later"] {
            checked.clock.advance(by: 1)
            try await checked.index(name, [name.lowercased() + ".jpg"])
        }
        let ids = try ["A", "B"].map { try #require(database.mediaItems(inFolder: checked.folder($0).id).first).id }
        (red, green) = (ids[0], ids[1])
        // Each has a content of its own, and none is a twin.
        checked.nas.addFile("Library/A/a.jpg", size: 200, modified: 2_000, content: "c")
        checked.nas.addFile("Library/B/b.jpg", size: 300, modified: 3_000, content: "d")
        for name in ["A", "B"] { try await open(name) }
        for (id, label) in [(red, Label.red), (green, .green)] {
            _ = try database.setMediaItemColorLabel(itemID: id, label: label)
        }
        await checked.indexer.readFingerprints(ofItems: ids)
        await checked.indexer.waitForFingerprints()
        if isChecked { try await checked.runAllDueChecks(checks) }
        checked.clock.advance(by: hour)
    }

    /// Opens a folder as the window does.
    func open(_ name: String) async throws {
        let id = try checked.folder(name).id
        let result = await checks.during(.openedFolder) {
            await Result { try await checked.indexer.rescanFolder(id, policy: .folderOpen) }
        }
        _ = try #require(result).get()
    }

    func item(_ id: Int64) throws -> MediaItem {
        try #require(try checked.catalog.database.mediaItems(ids: [id]).first)
    }

    /// Indexes `count` photos with the size of the red one in the folder `Raw`, and a labeled photo
    /// of another size in `Unread`. No check has read any of them.
    func addUnreadPhotos(ofRedSize count: Int) async throws {
        try await checked.index("Raw", [])
        for number in 1...count {
            nas.addFile("Library/Raw/\(number).raw", size: 200, modified: 9_000, content: "e")
        }
        try await indexAgain("Raw")
        try await checked.index("Unread", ["labeled.jpg"])
        let labeled = try #require(checked.catalog.database.mediaItems(inFolder: checked.folder("Unread").id).first)
        _ = try checked.catalog.database.setMediaItemColorLabel(itemID: labeled.id, label: .green)
    }

    func indexAgain(_ name: String) async throws {
        _ = try queueFolders(checked.catalog, [checked.folder(name).id])
        _ = try await checked.indexer.runNextJob()
    }

    /// Moves the red photo to `B`, and opens both folders.
    func moveRedPhoto() async throws {
        nas.move("Library/A/a.jpg", to: "Library/B/moved.jpg")
        for name in ["B", "A"] { try await open(name) }
        #expect(try item(red).isMissing)
    }

    /// Runs a whole check that only reads photos, and returns the files that it read.
    func readWhatIsLeft(hashingLimit: Int) async throws -> (check: ScheduledRescan, files: [String]) {
        _ = files.takeNames()
        var check = ScheduledRescan(readingWhatIsLeftAfter: nil, hashingLimit: hashingLimit)
        try await checked.indexer.matchLeftovers(&check)
        try await checked.indexer.rescanScheduledFolders(&check)
        return (check, files.takeNames())
    }

    func start() async throws -> Task<ChangeChecks.End?, Never> {
        let due = try #require(await checks.dueCheck())
        return Task { await checks.run(due, isAutomatic: true) }
    }
}

private extension Result where Failure == any Error {
    /// `Result(catching:)` can't wait.
    init(_ body: () async throws -> Success) async {
        do { self = .success(try await body()) } catch { self = .failure(error) }
    }
}

private enum Situation: CaseIterable {
    case checkedToday, neverChecked, checkIsRunning
}

@Test(.timeLimit(.minutes(1)), arguments: Situation.allCases)
private func aMovedPhotoGetsItsLabelBackSoonAfterIOpenedItsFolder(_ situation: Situation) async throws {
    let library = try await Library(isChecked: situation != .neverChecked)
    // This one could be the moved photo, too. No check has read it.
    try await library.checked.index("Unread", [])
    library.nas.addFile("Library/Unread/same-size.jpg", size: 200, modified: 9_000, content: "e")
    _ = try queueFolders(library.checked.catalog, [library.checked.folder("Unread").id])
    _ = try await library.checked.indexer.runNextJob()
    // This one is read last, and stands for many others.
    library.nas.addFile("Library/Later/later.jpg", size: 900, modified: 9_000)
    if situation == .checkedToday {
        let later = try library.checked.folder("Later")
        _ = try queueFolders(library.checked.catalog, [later.id])
        _ = try await library.checked.indexer.runNextJob()
    }

    let running: Task<ChangeChecks.End?, Never>
    if situation == .checkIsRunning {
        library.checked.clock.advance(by: 24 * hour)
        library.files.hold("later.jpg")
        running = try await library.start()
        try await library.files.waitUntilHeld()
    } else {
        running = Task { nil }
    }
    library.nas.move("Library/A/a.jpg", to: "Library/B/moved.jpg")
    try await library.open("B")
    try await library.open("A")
    #expect(try library.item(library.red).isMissing)
    library.files.release()

    let check: Task<ChangeChecks.End?, Never>
    if situation == .checkIsRunning {
        try await library.checked.pauses.waitForPause(1)
        _ = library.files.takeNames()
        library.files.hold("later.jpg")
        for _ in 0..<ChangeChecks.maxPausesForClicks { library.checked.pauses.endNext() }
        check = running
    } else {
        _ = library.files.takeNames()
        library.files.hold("later.jpg")
        check = try await library.start()
    }
    try await library.files.waitUntilHeld()
    let photo = try library.item(library.red)
    #expect(photo.path.displayPath == "Library/B/moved.jpg" && !photo.isMissing && photo.colorLabel == .red)
    // The window was told, too.
    let folderID = try library.checked.folder("B").id
    #expect(library.checked.events.received.contains {
        if case .found(let folders) = $0 { folders.contains(folderID) } else { false }
    })
    library.files.release()
    _ = await check.value
}

/// The new photo is read while the folder is opened, because the green one was there. So none is
/// left without a fingerprint.
@Test(.timeLimit(.minutes(1)))
func aPhotoThatReplacedALabeledOneGetsItsLabelBackSoon() async throws {
    let library = try await Library()
    library.nas.move("Library/A/a.jpg", to: "Library/B/b.jpg")
    try await library.open("B")
    let check = try await library.start()
    _ = await check.value
    let red = try library.item(library.red)
    #expect(red.path.displayPath == "Library/B/b.jpg" && !red.isMissing && red.colorLabel == .red)
    let green = try library.item(library.green)
    #expect(green.isMissing && green.colorLabel == .green)
    #expect(await library.checks.dueCheck() == nil)
}

@Test(.timeLimit(.minutes(1)))
func openingAnotherFolderDoesNotPutOffTheLabel() async throws {
    let library = try await Library()
    try await library.checked.index("Unread", ["later.jpg"])
    library.nas.move("Library/A/a.jpg", to: "Library/B/moved.jpg")
    try await library.open("B")
    library.files.hold("moved.jpg")
    let check = try await library.start()
    try await library.files.waitUntilHeld()
    try await library.open("Later")
    library.files.release()
    try await library.checked.pauses.waitForPause(1)
    library.files.hold("later.jpg")
    library.checked.pauses.endNext()
    try await library.files.waitUntilHeld()
    #expect(try library.item(library.red).path.displayPath == "Library/B/moved.jpg")
    library.files.release()
    _ = await check.value
}

@Test func theNextCheckBeginsWithNewPhotosThatTheLimitLeft() async throws {
    let library = try await Library()
    library.nas.move("Library/A/a.jpg", to: "Library/B/moved.jpg")
    try await library.open("B")
    let indexer = library.checked.indexer
    var check = ScheduledRescan(hashingLimit: 0)
    try await indexer.matchLeftovers(&check)
    #expect(try library.item(library.red).path.displayPath == "Library/A/a.jpg")
    var next = ScheduledRescan(readingWhatIsLeftAfter: check)
    try await indexer.matchLeftovers(&next)
    #expect(try library.item(library.red).path.displayPath == "Library/B/moved.jpg")
}

/// Otherwise they would use up the limit of each check, and the labeled photo would wait.
@Test(.timeLimit(.minutes(1)))
func manyPhotosOfTheSameSizeDoNotComeFirst() async throws {
    let library = try await Library()
    // With the moved one, 1,001 have its size.
    try await library.addUnreadPhotos(ofRedSize: 1_000)
    try await library.moveRedPhoto()
    let (check, files) = try await library.readWhatIsLeft(hashingLimit: 1)
    #expect(files == ["labeled.jpg"])

    var next = ScheduledRescan(readingWhatIsLeftAfter: check)
    try await library.checked.indexer.rescanScheduledFolders(&next)
    #expect(try library.item(library.red).path.displayPath == "Library/B/moved.jpg")
    #expect(await library.checks.dueCheck() == nil)
}

@Test(.timeLimit(.minutes(1)))
func aThousandPhotosOfTheSameSizeComeFirst() async throws {
    let library = try await Library()
    // With the moved one, 1,000 have its size. That is all the check may read.
    try await library.addUnreadPhotos(ofRedSize: 999)
    try await library.moveRedPhoto()
    let files = try await library.readWhatIsLeft(hashingLimit: 1_000).files
    #expect(files.count == 1_000 && !files.contains("labeled.jpg"))
    let red = try library.item(library.red)
    #expect(red.path.displayPath == "Library/B/moved.jpg" && !red.isMissing && red.colorLabel == .red)
}

/// No check reads them, so they take no time, and the moved photo doesn't have to wait for its turn.
@Test(.timeLimit(.minutes(1)))
func manyPhotosThatNoCheckReadsDoNotPutOffTheLabel() async throws {
    let library = try await Library()
    try await library.addUnreadPhotos(ofRedSize: 1_001)
    // As if the first indexing of their folder had failed after it had saved them.
    try library.checked.catalog.database.write { db in
        try db.execute(
            sql: "UPDATE folders SET index_state = 'stale', last_checked_at = NULL WHERE display_name = 'Raw'"
        )
    }
    library.nas.failListing(of: "Library/Raw", .permissionDenied)
    try await library.indexAgain("Raw")
    let raw = try library.checked.folder("Raw")
    #expect(raw.failure != nil && raw.wasNeverFinished)
    #expect(try library.checked.catalog.database.itemIDsWithoutFingerprint(inFolders: [raw.id]).count == 1_001)

    try await library.moveRedPhoto()
    #expect(try await library.readWhatIsLeft(hashingLimit: 1).files == ["moved.jpg"])
    let red = try library.item(library.red)
    #expect(red.path.displayPath == "Library/B/moved.jpg" && !red.isMissing && red.colorLabel == .red)
}

private enum Unneeded: CaseIterable {
    case nothingChanged, onlyMissing, isBack, checkingWasStopped, readingWasStopped
}

@Test(.timeLimit(.minutes(1)), arguments: Unneeded.allCases)
private func openingAFolderStartsNoCheck(_ situation: Unneeded) async throws {
    let library = try await Library()
    switch situation {
    case .nothingChanged:
        break
    case .onlyMissing:
        library.nas.remove("Library/B/b.jpg")
    case .isBack:
        library.nas.move("Library/B/b.jpg", to: "Library/b.jpg")
        try await library.open("B")
        #expect(try library.item(library.green).isMissing)
        library.nas.move("Library/b.jpg", to: "Library/B/b.jpg")
    case .checkingWasStopped:
        try await library.checked.stopACheck(library.checks)
        library.nas.addFile("Library/B/new.jpg", size: 700)
    case .readingWasStopped:
        try await library.checked.index("Unread", ["held.jpg"])
        library.files.hold("held.jpg")
        let reading = try await library.start()
        try await library.files.waitUntilHeld()
        await library.checks.stop(onlyReading: true)
        library.files.release()
        _ = await reading.value
        library.nas.addFile("Library/B/new.jpg", size: 700)
    }
    try await library.open("B")
    #expect(await library.checks.dueCheck() == nil)
}
