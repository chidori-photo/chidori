// Covers how labels stay with their photos in
// features/indexing/folder-rescan.feature.
import Foundation
import Testing
import ChidoriDomain
@testable import ChidoriServices
@testable import ChidoriPersistence

private let inbox = "Library/Inbox/IMG_0001.JPG"
private let archive = "Library/Archive/IMG_0001.JPG"

/// A library whose photo `inbox`, with the content "a", is red, and hashed
/// unless `isHashed` is false.
private func makeLabeledInbox(isHashed: Bool = true) async throws -> MoveLibrary {
    let library = try MoveLibrary()
    library.nas.addFolders("Library/Inbox", "Library/Archive", "Library/Third")
    library.nas.addPhoto(inbox, "a")
    try await library.indexEverything()
    if isHashed {
        try await library.rescanAll()
    }
    try library.label(inbox, .red)
    return library
}

private extension FakeNAS {
    /// Puts a photo there whose size, times and capture date follow from its
    /// content, so that a copy or a moved file is the same in every detail.
    func addPhoto(_ path: String, _ content: Character) {
        let number = Int64(content.asciiValue ?? 0)
        addFile(path, size: 100 + number, modified: number * 1_000, content: content)
        setCaptureDate(number, of: path)
    }
}

private extension MoveLibrary {
    /// The labels of all items at a path, missing ones included.
    func labels(_ path: String) throws -> [Label?] {
        try items(path).map(\.colorLabel)
    }
}

/// Runs an action once, however often it is called.
private final class Once: @unchecked Sendable {
    private let lock = NSLock()
    private var isDone = false

    func callAsFunction(_ action: () -> Void) {
        if lock.withLock({ isDone ? false : { isDone = true; return true }() }) {
            action()
        }
    }
}

// MARK: - Labels set while matching runs

@Test func labelSetOnTheMovedPhotoWhileMatchingRunsIsKept() async throws {
    let library = try await makeLabeledInbox()
    library.nas.move(inbox, to: archive)
    _ = try await library.rescan("Library/Archive", policy: .folderOpen)
    _ = try await library.rescan("Library/Inbox", policy: .folderOpen)

    library.catalog.writer.setBeforeMatch { try? library.label(archive, .blue) }
    try await library.rescanAll()

    #expect(try library.labels(archive) == [.blue])
    #expect(try library.labels(inbox) == [.red])
    #expect(try library.item(inbox).isMissing)
    #expect(try !library.item(archive).isProvisional)
}

@Test(arguments: [archive, inbox])
func labelChangedWhileReplacedPhotosAreMatchedIsKept(changed: String) async throws {
    let library = try await makeLabeledInbox()
    library.nas.move(inbox, to: archive)
    library.nas.addPhoto(inbox, "b")

    library.catalog.writer.setBeforeMatch { try? library.label(changed, .blue) }
    try await library.rescanAll()

    // Either the new photo got a label of its own, or the old photo that was
    // found again did. Nothing may move then.
    #expect(try library.labels(changed) == [.blue])
    #expect(try library.labels(changed == inbox ? archive : inbox) == (changed == inbox ? [nil] : [.red]))
}

// MARK: - Labels changed while files are read

@Test func indexJobDoesNotBringBackWhatRelabelingForgot() async throws {
    let library = try await makeLabeledInbox()
    library.nas.addPhoto(inbox, "b")
    try await library.rescanAll()

    let once = Once()
    library.nas.setBeforeMetadata { path in
        if path == inbox { once { try? library.label(inbox, .blue) } }
    }
    try await library.indexEverything()
    library.nas.addPhoto(archive, "a")
    try await library.rescanAll()

    #expect(try library.labels(inbox) == [.blue])
    #expect(try library.labels(archive) == [nil])
}

@Test(arguments: [RescanPolicy.folderOpen, .scheduled])
func rescanRemembersThePhotoThatWasRelabeledMeanwhile(policy: RescanPolicy) async throws {
    let library = try await makeLabeledInbox()
    library.nas.addPhoto(inbox, "b")
    try await library.rescanAll()
    // A changed file gets its new fingerprint in the pass after.
    try await library.rescanAll()

    // The user sees photo b and labels it, while chidori reads photo c.
    library.nas.addPhoto(inbox, "c")
    let once = Once()
    library.nas.setBeforeMetadata { path in
        if path == inbox { once { try? library.label(inbox, .blue) } }
    }
    _ = try await library.rescan("Library/Inbox", policy: policy)
    library.nas.addPhoto(archive, "a")
    try await library.rescanAll()
    #expect(try library.labels(archive) == [nil])
    #expect(try library.labels(inbox) == [.blue])

    library.nas.addPhoto("Library/Third/IMG_0001.JPG", "b")
    try await library.rescanAll()
    #expect(try library.labels("Library/Third/IMG_0001.JPG") == [.blue])
    #expect(try library.labels(inbox) == [nil])
}

// MARK: - Stops and limits

enum Interruption: CaseIterable, Sendable {
    case limit, stop, disconnect
}

@Test(arguments: Interruption.allCases, [1, 2])
func interruptedPassStillKnowsTheFirstPhoto(interruption: Interruption, replacements: Int) async throws {
    let library = try await makeLabeledInbox()
    if replacements == 2 {
        library.nas.addPhoto(inbox, "b")
        _ = try await library.rescan("Library/Inbox", policy: .folderOpen)
    }
    library.nas.addPhoto(inbox, "c")
    // Seen first without hashing, so that the pass has to hash it.
    _ = try await library.rescan("Library/Inbox", policy: .folderOpen)
    library.nas.addPhoto(inbox, "d")
    library.nas.addPhoto("Library/Inbox/z.jpg", "e")

    library.nas.setBeforeHash { path in
        guard path == "Library/Inbox/z.jpg" else { return }
        switch interruption {
        case .limit: break
        case .stop: withUnsafeCurrentTask { $0?.cancel() }; throw CancellationError()
        case .disconnect: throw ContentHashingError.unavailable
        }
    }
    try? await library.indexer.rescanScheduledFolders(hashingLimit: interruption == .limit ? 1 : 50_000)
    library.nas.setBeforeHash(nil)

    library.nas.addPhoto(archive, "a")
    try await library.rescanAll()
    try await library.rescanAll()
    #expect(try library.labels(archive) == [.red])
    #expect(try library.labels(inbox) == [nil])
}

@Test(arguments: [1, 50_000])
func emptyFileIsNeverProvisional(hashingLimit: Int) async throws {
    let library = try MoveLibrary()
    library.nas.addFolders("Library/Inbox")
    try await library.indexEverything()
    library.nas.addFile("Library/Inbox/empty.jpg", size: 0)
    library.nas.addPhoto("Library/Inbox/z.jpg", "a")
    try await library.indexer.rescanScheduledFolders(hashingLimit: hashingLimit)
    #expect(try !library.item("Library/Inbox/empty.jpg").isProvisional)
}

/// Cancels a task that is only known after the callback was set.
private final class CancelBox: @unchecked Sendable {
    private let lock = NSLock()
    private var task: Task<Void, any Error>?

    func set(_ task: Task<Void, any Error>) { lock.withLock { self.task = task } }
    func cancel() -> Bool {
        lock.withLock {
            task?.cancel()
            return task != nil
        }
    }
}

@Test func matchingStopsBetweenTwoMatchesAndContinuesLater() async throws {
    let library = try MoveLibrary()
    library.nas.addFolders("Library/Inbox", "Library/Archive")
    let names = ["1.jpg", "2.jpg", "3.jpg"]
    for (name, content) in zip(names, "abc") {
        library.nas.addPhoto("Library/Inbox/" + name, content)
    }
    try await library.indexEverything()
    try await library.rescanAll()
    for name in names { library.nas.move("Library/Inbox/" + name, to: "Library/Archive/" + name) }

    let box = CancelBox()
    library.catalog.writer.setBeforeMatch {
        while !box.cancel() { Thread.sleep(forTimeInterval: 0.001) }
    }
    let pass = Task { try await library.rescanAll() }
    box.set(pass)
    await #expect(throws: CancellationError.self) { try await pass.value }
    #expect(try library.missingPaths().count == 2)

    library.catalog.writer.setBeforeMatch(nil)
    try await library.rescanAll()
    #expect(try library.missingPaths().isEmpty)
}

/// All empty files have the same fingerprint.
@Test func emptyFilesAreNeverMatched() async throws {
    let library = try MoveLibrary()
    library.nas.addFolders("Library/Inbox", "Library/Archive")
    library.nas.addFile(inbox, size: 0)
    try await library.indexEverything()
    try await library.rescanAll()
    try library.label(inbox, .red)
    library.nas.move(inbox, to: archive)
    try await library.rescanAll()
    #expect(try library.item(inbox).isMissing)
    #expect(try library.labels(inbox) == [.red])
    #expect(try library.labels(archive) == [nil])
}

// MARK: - What the window has to show

/// Both folders were up to date before, so only matching changes them.
@Test(arguments: [true, false])
func checkTellsWhichFoldersMatchingChanged(isReplaced: Bool) async throws {
    let library = try await makeLabeledInbox()
    library.nas.move(inbox, to: archive)
    if isReplaced { library.nas.addPhoto(inbox, "b") }
    _ = try await library.rescan("Library/Archive", policy: .folderOpen)
    _ = try await library.rescan("Library/Inbox", policy: .folderOpen)

    var check = ScheduledRescan()
    try await library.indexer.rescanScheduledFolders(&check)
    #expect(try library.labels(archive) == [.red])
    #expect(check.changes.itemFolderIDs == (try [library.folder("Library/Archive").id, library.folder("Library/Inbox").id]))
    #expect(!check.changes.hasFolderChanges)
}

/// A missing folder is shown only while it has items.
@Test func checkTellsThatAMissingFolderLostItsLastItem() async throws {
    let library = try await makeLabeledInbox()
    library.nas.remove("Library/Inbox")
    try await library.rescanAll()
    library.nas.addPhoto(archive, "a")

    var check = ScheduledRescan()
    try await library.indexer.rescanScheduledFolders(&check)
    #expect(try library.labels(archive) == [.red])
    #expect(check.changes.hasFolderChanges)
}

/// What an earlier rescan left over is matched when a check starts, but not
/// again whenever it goes on after a click.
@Test func interruptedCheckMatchesWhatWasLeftOverOnlyOnce() async throws {
    let library = try await makeLabeledInbox()
    library.nas.move(inbox, to: archive)
    library.nas.failLookup(of: inbox, .permissionDenied)
    _ = try await library.rescan("Library/Archive")
    #expect(try library.item(archive).isProvisional)

    library.nas.addPhoto("Library/Third/new.jpg", "b")
    library.nas.setBeforeHash { _ in throw CancellationError() }
    func runPart(of check: inout ScheduledRescan) async {
        await #expect(throws: CancellationError.self) {
            try await library.indexer.rescanScheduledFolders(&check)
        }
    }
    var check = ScheduledRescan()
    await runPart(of: &check)
    // Matching looks up whether the old file is still there.
    let lookups = library.nas.lookups.count { $0 == inbox }
    await runPart(of: &check)
    await runPart(of: &check)
    #expect(library.nas.lookups.count { $0 == inbox } == lookups)
    #expect(try library.labels(archive) == [nil])

    library.nas.failLookup(of: inbox, nil)
    var next = ScheduledRescan()
    await runPart(of: &next)
    #expect(try library.labels(archive) == [.red])
}

/// With its limit used up, a check that goes on would only list folders again
/// that it can't finish.
@Test func checkInterruptedWhileMatchingAfterItsLimitOnlyFinishesMatching() async throws {
    let library = try MoveLibrary()
    library.nas.addFolders("Library/Inbox", "Library/Archive")
    library.nas.addPhoto("Library/Inbox/1.jpg", "a")
    library.nas.addPhoto("Library/Inbox/2.jpg", "b")
    try await library.indexEverything()
    try await library.rescanAll()
    library.nas.move("Library/Inbox/1.jpg", to: "Library/Archive/1.jpg")
    library.nas.move("Library/Inbox/2.jpg", to: "Library/Archive/2.jpg")
    library.nas.addPhoto("Library/Archive/3.jpg", "c")

    let box = CancelBox()
    library.catalog.writer.setBeforeMatch {
        while !box.cancel() { Thread.sleep(forTimeInterval: 0.001) }
    }
    let state = Task { () -> ScheduledRescan in
        var check = ScheduledRescan(hashingLimit: 2)
        await #expect(throws: CancellationError.self) {
            try await library.indexer.rescanScheduledFolders(&check)
        }
        return check
    }
    box.set(Task { await withTaskCancellationHandler { _ = await state.value } onCancel: { state.cancel() } })
    var check = await state.value
    library.catalog.writer.setBeforeMatch(nil)
    #expect(try library.missingPaths().count == 1)

    let listings = library.nas.listings.count
    try await library.indexer.rescanScheduledFolders(&check)
    #expect(try library.missingPaths().isEmpty)
    #expect(library.nas.listings.count == listings)
}

// MARK: - Modification times

@Test func unchangedOriginalOfACopyKeepsItsFingerprint() async throws {
    let library = try await makeLabeledInbox()
    library.nas.addPhoto(archive, "a")
    library.nas.shiftLookupTimes(by: 1)
    _ = try await library.rescan("Library/Archive")
    #expect(try library.item(inbox).contentFingerprint != nil)
    #expect(try library.labels(inbox) == [.red])
    #expect(try library.labels(archive) == [nil])
}

@Test func timeThatDiffersByLessThanASecondIsNoChange() async throws {
    let library = try await makeLabeledInbox()
    let before = try library.item(inbox)
    library.nas.addFile(inbox, size: before.fileSize, modified: before.modifiedAt + 400, content: "a")
    library.nas.setBeforeHash { Issue.record("read \($0) for a fingerprint") }
    library.nas.setBeforeMetadata { Issue.record("read the metadata of \($0)") }

    for policy in [RescanPolicy.folderOpen, .scheduled, .scheduled] {
        #expect(try await !library.rescan("Library/Inbox", policy: policy).itemsChanged)
        #expect(try library.item(inbox) == before)
    }
    #expect(before.contentFingerprint != nil)
}

@Test func missingPhotoIsBackWithATimeThatDiffersByLessThanASecond() async throws {
    let library = try await makeLabeledInbox()
    let before = try library.item(inbox)
    library.nas.remove(inbox)
    try await library.rescanAll()
    #expect(try library.item(inbox).isMissing)

    library.nas.addFile(inbox, size: before.fileSize, modified: before.modifiedAt + 400, content: "a")
    library.nas.setBeforeHash { Issue.record("read \($0) for a fingerprint") }
    try await library.rescanAll()
    let after = try library.item(inbox)
    #expect(!after.isMissing)
    #expect(after.id == before.id)
    #expect(after.contentFingerprint == before.contentFingerprint)
}

@Test func missingFingerprintIsAddedWithoutReadingAnythingElse() async throws {
    let library = try await makeLabeledInbox(isHashed: false)
    let before = try library.item(inbox)
    library.nas.addFile(inbox, size: before.fileSize, modified: before.modifiedAt + 400, content: "a")
    library.nas.setBeforeMetadata { Issue.record("read the metadata of \($0)") }

    let report = try await library.rescan("Library/Inbox")
    #expect(!report.itemsChanged)
    #expect(try library.item(inbox).contentFingerprint != nil)
    #expect(try library.item(inbox).modifiedAt == before.modifiedAt)

    library.nas.setBeforeHash { if $0 == inbox { Issue.record("read it again for a fingerprint") } }
    try await library.rescanAll()
}

// MARK: - Photos replaced while they are checked

@Test(arguments: [false, true])
func photoReplacedWhileItIsCheckedDoesNotPassItsLabelOn(duringReading: Bool) async throws {
    let library = try await makeLabeledInbox(isHashed: false)
    let first = try library.item(inbox)
    #expect(first.contentFingerprint == nil)

    // Another photo with the same size, after the check has listed the folder.
    let once = Once()
    let replace: @Sendable (String) -> Void = { [nas = library.nas] path in
        guard path == inbox else { return }
        once {
            nas.addFile(inbox, size: first.fileSize, modified: 200_000, content: "b")
            nas.setCaptureDate(200, of: inbox)
        }
    }
    if duringReading {
        library.nas.setAfterReading(replace)
    } else {
        library.nas.setBeforeHash(replace)
    }
    try await library.rescanAll()
    #expect(try library.item(inbox) == first)

    library.nas.move(inbox, to: archive)
    try await library.rescanAll()

    #expect(try library.item(inbox).id == first.id)
    #expect(try library.item(inbox).isMissing)
    #expect(try library.labels(inbox) == [.red])
    #expect(try library.labels(archive) == [nil])
}

@Test func photoReplacedWhileItIsCheckedIsReadByTheNextCheck() async throws {
    let library = try await makeLabeledInbox(isHashed: false)
    let size = try library.item(inbox).fileSize
    let once = Once()
    library.nas.setBeforeHash { [nas = library.nas] path in
        guard path == inbox else { return }
        once { nas.addFile(inbox, size: size, modified: 200_000, content: "b") }
    }
    try await library.rescanAll()
    #expect(try library.item(inbox).contentFingerprint == nil)

    try await library.rescanAll()
    #expect(try library.item(inbox).contentFingerprint == fingerprint("b", size: size))
    #expect(try library.item(inbox).modifiedAt == 200_000)
}

// MARK: - Replaced photos

@Test func swapDoesNotLeaveTheOldPhotosLabelOnItsReplacement() async throws {
    let library = try await makeLabeledInbox()
    library.nas.move(inbox, to: archive)
    library.nas.addPhoto(inbox, "b")
    _ = try await library.rescan("Library/Archive", policy: .folderOpen)
    // The user finds the old photo without its label and adds it again.
    try library.label(archive, .red)
    try await library.rescanAll()

    #expect(try library.labels(archive) == [.red])
    #expect(try library.labels(inbox) == [nil])
}

@Test func itemReplacedByAReturningPhotoIsFoundByItsFirstFingerprint() async throws {
    let library = try MoveLibrary()
    library.nas.addFolders("Library/Inbox", "Library/Archive")
    library.nas.addPhoto(inbox, "a")
    try await library.indexEverything()
    try await library.rescanAll()
    library.nas.remove(inbox)
    try await library.rescanAll()
    library.nas.addPhoto(inbox, "b")
    try await library.rescanAll()
    let red = try #require(try library.items(inbox).first { !$0.isMissing })
    _ = try library.catalog.database.setMediaItemColorLabel(itemID: red.id, label: .red)
    library.nas.addPhoto(inbox, "c")
    try await library.rescanAll()

    // An index job finds the very first photo there again.
    library.nas.addPhoto(inbox, "a")
    try await library.indexEverything()
    library.nas.addPhoto(archive, "b")
    try await library.rescanAll()

    #expect(try library.item(archive).id == red.id)
    #expect(try library.labels(archive) == [.red])
    #expect(try library.labels(inbox) == [nil])
}

/// A photo that is still being copied can't be read at first.
@Test(arguments: [true, false])
func replacementThatIsUnreadableAtFirstDoesNotKeepTheLabel(foundWhileUnreadable: Bool) async throws {
    let library = try await makeLabeledInbox()
    library.nas.addFile(inbox, size: 50, modified: 500_000, content: "9")
    library.nas.setUnreadable(inbox)
    if foundWhileUnreadable {
        library.nas.addPhoto(archive, "a")
    }
    try await library.rescanAll()
    // Nobody can tell yet whether this is another photo or an edit.
    #expect(try library.labels(inbox) == [.red])

    library.nas.addPhoto(inbox, "b")
    library.nas.setUnreadable(inbox, false)
    library.nas.addPhoto(archive, "a")
    try await library.rescanAll()
    #expect(try library.labels(archive) == [.red])
    #expect(try library.labels(inbox) == [nil])
}

@Test(arguments: [97, nil] as [Int64?])
func editThatIsUnreadableAtFirstKeepsTheLabel(captureDate: Int64?) async throws {
    let library = try await makeLabeledInbox()
    library.nas.addFile(inbox, size: 50, modified: 500_000, content: "9")
    library.nas.setUnreadable(inbox)
    try await library.rescanAll()
    library.nas.addFile(inbox, size: 60, modified: 600_000, content: "8")
    library.nas.setCaptureDate(captureDate, of: inbox)
    library.nas.setUnreadable(inbox, false)
    try await library.rescanAll()
    library.nas.addPhoto(archive, "a")
    try await library.rescanAll()
    #expect(try library.labels(inbox) == [.red])
    #expect(try library.labels(archive) == [nil])
}

@Test func photoThatDisappearsWhileItsReplacementIsUnreadableIsFoundAgain() async throws {
    let library = try await makeLabeledInbox()
    library.nas.addFile(inbox, size: 50, modified: 500_000, content: "9")
    library.nas.setUnreadable(inbox)
    try await library.rescanAll()
    library.nas.remove(inbox)
    library.nas.addPhoto("Library/Archive/other.jpg", "a")
    try await library.rescanAll()
    #expect(try library.labels("Library/Archive/other.jpg") == [.red])
    #expect(try library.items(inbox).isEmpty)
}

/// The missing item stands for the first photo, so its replacement mustn't bring
/// it back, not even one of the same size.
@Test func replacementThatComesBackDoesNotGetTheLabel() async throws {
    let library = try MoveLibrary()
    library.nas.addFolders("Library/Inbox", "Library/Archive")
    library.nas.addFile(inbox, modified: 1_000, content: "a")
    library.nas.setCaptureDate(1, of: inbox)
    try await library.indexEverything()
    try await library.rescanAll()
    try library.label(inbox, .red)
    library.nas.addFile(inbox, modified: 2_000, content: "b")
    library.nas.setCaptureDate(2, of: inbox)
    try await library.rescanAll()
    library.nas.remove(inbox)
    try await library.rescanAll()
    library.nas.addFile(inbox, modified: 2_000, content: "b")
    try await library.rescanAll()

    let present = try library.items(inbox).filter { !$0.isMissing }
    #expect(present.map(\.colorLabel) == [nil])
    library.nas.addFile(archive, modified: 1_000, content: "a")
    library.nas.setCaptureDate(1, of: archive)
    try await library.rescanAll()
    #expect(try library.labels(archive) == [.red])
}

@Test func firstPhotoIsRememberedThroughSeveralReplacements() async throws {
    let library = try await makeLabeledInbox()
    for content in "bcd" {
        library.nas.addPhoto(inbox, content)
        try await library.rescanAll()
    }
    library.nas.addPhoto(archive, "a")
    library.nas.addPhoto("Library/Third/IMG_0001.JPG", "b")
    try await library.rescanAll()
    #expect(try library.labels(archive) == [.red])
    #expect(try library.labels("Library/Third/IMG_0001.JPG") == [nil])
    #expect(try library.labels(inbox) == [nil])
}

@Test func photoThatIsBackInItsPlaceKeepsItsLabelNextToACopy() async throws {
    let library = try await makeLabeledInbox()
    let id = try library.item(inbox).id
    library.nas.addPhoto(inbox, "b")
    try await library.rescanAll()
    library.nas.addPhoto(inbox, "a")
    try await library.rescanAll()
    library.nas.addPhoto(archive, "a")
    try await library.rescanAll()
    #expect(try library.item(inbox).id == id)
    #expect(try library.labels(inbox) == [.red])
    #expect(try library.labels(archive) == [nil])
}

@Test func relabelingAReplacedPhotoKeepsTheLabelThere() async throws {
    let library = try await makeLabeledInbox()
    library.nas.addPhoto(inbox, "b")
    try await library.rescanAll()
    try library.label(inbox, .blue)
    library.nas.addPhoto(archive, "a")
    try await library.rescanAll()
    #expect(try library.labels(inbox) == [.blue])
    #expect(try library.labels(archive) == [nil])
}

@Test func indexJobRemembersAReplacedPhoto() async throws {
    let library = try await makeLabeledInbox()
    library.nas.addPhoto(inbox, "b")
    try await library.indexEverything()
    library.nas.addPhoto(archive, "a")
    try await library.rescanAll()
    #expect(try library.labels(archive) == [.red])
    #expect(try library.labels(inbox) == [nil])
}

/// Without a label, the item belongs to the photo that is there now.
@Test func unlabeledPhotoThatReplacedAnotherIsFollowedItself() async throws {
    let library = try MoveLibrary()
    library.nas.addFolders("Library/Inbox", "Library/Archive")
    library.nas.addPhoto(inbox, "a")
    try await library.indexEverything()
    try await library.rescanAll()
    let id = try library.item(inbox).id
    library.nas.addPhoto(inbox, "b")
    try await library.rescanAll()
    try await library.rescanAll()
    library.nas.move(inbox, to: archive)
    try await library.rescanAll()
    #expect(try library.item(archive).id == id)
}

// MARK: - What isn't a match

@Test func onlyOneOfTwoNewCopiesNeverGetsTheLabel() async throws {
    let library = try await makeLabeledInbox()
    library.nas.move(inbox, to: archive)
    library.nas.addPhoto("Library/Third/IMG_0001.JPG", "a")
    try await library.rescanAll()
    #expect(try library.item(inbox).isMissing)
    #expect(try library.labels(inbox) == [.red])
    #expect(try library.labels(archive) == [nil])
    #expect(try library.labels("Library/Third/IMG_0001.JPG") == [nil])
}

@Test func replacedPhotoWaitsBehindMissingItemsWithItsFingerprint() async throws {
    let library = try MoveLibrary()
    library.nas.addFolders("Library/Inbox", "Library/Archive", "Library/Third")
    let copies = ["Library/Third/1.jpg", "Library/Third/2.jpg"]
    for path in copies + [inbox] {
        library.nas.addPhoto(path, "a")
    }
    try await library.indexEverything()
    try await library.rescanAll()
    try library.label(inbox, .red)
    library.nas.addPhoto(inbox, "b")
    copies.forEach(library.nas.remove)
    library.nas.addPhoto(archive, "a")
    try await library.rescanAll()

    // Any of the three may have been moved.
    #expect(try library.missingPaths() == copies)
    #expect(try library.labels(inbox) == [.red])
    #expect(try library.labels(archive) == [nil])
}

/// Two labeled copies were replaced, so the photo may be either of them.
@Test func photoThatTwoItemsRememberIsNeverMatched() async throws {
    let library = try MoveLibrary()
    library.nas.addFolders("Library/Inbox", "Library/Archive", "Library/Third")
    let third = "Library/Third/IMG_0001.JPG"
    library.nas.addPhoto(inbox, "a")
    library.nas.addPhoto(third, "a")
    try await library.indexEverything()
    try await library.rescanAll()
    try library.label(inbox, .red)
    try library.label(third, .blue)
    library.nas.addPhoto(inbox, "b")
    library.nas.addPhoto(third, "c")
    library.nas.addPhoto(archive, "a")
    try await library.rescanAll()
    #expect(try library.labels(inbox) == [.red])
    #expect(try library.labels(third) == [.blue])
    #expect(try library.labels(archive) == [nil])
}

@Test func photoMovedTwiceBeforeMatchingKeepsItsLabel() async throws {
    let library = try await makeLabeledInbox()
    // Another file of the same size holds up matching.
    library.nas.addFile("Library/Third/other.jpg", size: 197, modified: 9_000, content: "f")
    _ = try await library.rescan("Library/Third", policy: .folderOpen)
    library.nas.move(inbox, to: archive)
    _ = try await library.rescan("Library/Archive")
    #expect(try library.item(archive).isProvisional)
    #expect(try library.item(archive).contentFingerprint != nil)

    // The first new place is missing too, but nobody knew that item.
    library.nas.move(archive, to: "Library/Third/IMG_0001.JPG")
    try await library.rescanAll()
    #expect(try library.labels("Library/Third/IMG_0001.JPG") == [.red])
}

@Test func matchingWaitsForALookupThatFailed() async throws {
    let library = try await makeLabeledInbox()
    library.nas.move(inbox, to: archive)
    library.nas.failLookup(of: inbox, .permissionDenied)
    _ = try await library.rescan("Library/Archive")
    #expect(try library.item(archive).isProvisional)
    #expect(try library.labels(archive) == [nil])

    library.nas.failLookup(of: inbox, nil)
    _ = try await library.rescan("Library/Archive")
    #expect(try library.labels(archive) == [.red])
    #expect(try library.items(inbox).isEmpty)
}

// MARK: - Labels set through a window that hasn't caught up

/// Matching at the start of a check moves the red item to the archive. The window
/// still shows it in the inbox, where another photo is now.
@Test(arguments: [.blue, nil] as [Label?])
func labelForAnItemThatMovedSinceItWasShownIsRefused(label: Label?) async throws {
    let library = try await makeLabeledInbox()
    library.nas.move(inbox, to: archive)
    library.nas.addPhoto(inbox, "b")
    _ = try await library.rescan("Library/Inbox", policy: .folderOpen)
    let shown = try library.item(inbox)
    try await library.rescanAll()
    #expect(try library.item(archive).id == shown.id)

    #expect(throws: CatalogError.mediaItemMoved(shown.id)) {
        try library.catalog.database.setMediaItemColorLabels([shown], label: label)
    }
    #expect(try library.labels(archive) == [.red])
    #expect(try library.labels(inbox) == [nil])
}

/// The window still shows photo a when the catalog has photo b there already.
@Test func labelForAPhotoThatWasReplacedSinceItWasShownIsRefused() async throws {
    let library = try await makeLabeledInbox()
    let shown = try library.item(inbox)
    library.nas.addPhoto(inbox, "b")
    try await library.rescanAll()
    #expect(throws: CatalogError.mediaItemMoved(shown.id)) {
        try library.catalog.database.setMediaItemColorLabels([shown], label: .blue)
    }

    library.nas.addPhoto(archive, "a")
    try await library.rescanAll()
    #expect(try library.labels(archive) == [.red])
    #expect(try library.labels(inbox) == [nil])
}

// MARK: - When a replaced photo may take its label along

/// The folder of the original isn't read again until after the copy was found.
@Test func originalBackInItsPlaceKeepsItsLabelWhenACopyIsCheckedFirst() async throws {
    let library = try await makeLabeledInbox()
    let id = try library.item(inbox).id
    library.nas.addPhoto(inbox, "b")
    try await library.rescanAll()
    library.nas.addPhoto(inbox, "a")
    _ = try await library.rescan("Library/Inbox", policy: .folderOpen)
    library.nas.addPhoto(archive, "a")
    _ = try await library.rescan("Library/Archive")
    #expect(try library.labels(inbox) == [.red])
    #expect(try library.labels(archive) == [nil])

    try await library.rescanAll()
    #expect(try library.item(inbox).id == id)
    #expect(try library.labels(inbox) == [.red])
    #expect(try library.item(inbox).replacedPhoto == nil)
    #expect(try library.labels(archive) == [nil])
}

/// The catalog has a fingerprint of the replacement, but the file on the NAS
/// changed after that, or can't be looked up.
@Test(arguments: ["original", "another photo", "deleted", "failed lookup"])
func replacedPhotoWaitsUntilTheFileInItsPlaceIsKnown(state: String) async throws {
    let library = try await makeLabeledInbox()
    library.nas.addPhoto(inbox, "b")
    try await library.rescanAll()
    try await library.rescanAll()
    #expect(try library.item(inbox).contentFingerprint != nil)
    #expect(try library.item(inbox).replacedPhoto != nil)
    library.nas.addPhoto(archive, "a")
    switch state {
    case "original": library.nas.addPhoto(inbox, "a")
    case "another photo": library.nas.addPhoto(inbox, "c")
    case "deleted": library.nas.remove(inbox)
    default: library.nas.failLookup(of: inbox, .permissionDenied)
    }
    _ = try await library.rescan("Library/Archive")
    #expect(try library.labels(inbox) == [.red])
    #expect(try library.labels(archive) == [nil])
    #expect(try library.item(archive).isProvisional)

    library.nas.failLookup(of: inbox, nil)
    try await library.rescanAll()
    #expect(try library.labels(inbox) == (state == "deleted" ? [] : [state == "original" ? .red : nil]))
    #expect(try library.labels(archive) == [state == "original" ? nil : .red])
}
