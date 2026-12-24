// Covers "A label stays with the photo I gave it to" and the scenarios after it in
// features/indexing/folder-rescan.feature (decision 0017, section 8).
import Testing
import ChidoriDomain
@testable import ChidoriServices
@testable import ChidoriPersistence

/// The ways chidori notices that a file was replaced.
enum ReplacementCheck: CaseIterable, Sendable {
    case indexJob, openingTheFolder, scheduledRescan
}

extension MoveLibrary {
    func run(_ check: ReplacementCheck, in folder: String = "Library/Inbox") async throws {
        switch check {
        case .indexJob: try await indexEverything()
        case .openingTheFolder: _ = try await rescan(folder, policy: .folderOpen)
        case .scheduledRescan: try await rescanAll()
        }
    }

    func present(_ path: String) throws -> MediaItem {
        try #require(try items(path).first { !$0.isMissing })
    }

    func missing(_ path: String) throws -> MediaItem {
        try #require(try items(path).first(where: \.isMissing))
    }
}

/// Another capture date than photo a, the same one, or none.
@Test(arguments: ReplacementCheck.allCases, [98, 97, nil] as [Int64?])
func photoThatReplacesALabeledOneStartsEmpty(check: ReplacementCheck, captureDate: Int64?) async throws {
    let library = try await makeLabeledInbox()
    let old = try library.item(inbox)
    library.nas.addPhoto(inbox, "b")
    library.nas.setCaptureDate(captureDate, of: inbox)
    try await library.run(check)

    let new = try library.present(inbox)
    #expect(new.id != old.id)
    #expect(new.colorLabel == nil)
    #expect(new.modifiedAt == 98_000)
    #expect(new.captureDate == captureDate)
    let missing = try library.missing(inbox)
    #expect(missing.id == old.id)
    #expect(missing.colorLabel == .red)
    #expect(missing.fileSize == old.fileSize && missing.modifiedAt == old.modifiedAt)
    #expect(missing.contentFingerprint == old.contentFingerprint)
    #expect(missing.metadata == old.metadata)
}

@Test(arguments: ReplacementCheck.allCases)
func labelFollowsTheFirstPhotoAfterThreeOthersTookItsName(check: ReplacementCheck) async throws {
    let library = try await makeLabeledInbox()
    let old = try library.item(inbox)
    for content in "bcd" {
        library.nas.addPhoto(inbox, content)
        library.clock.advance(by: 1_000)
        try await library.run(check)
        #expect(try library.present(inbox).colorLabel == nil)
        #expect(try library.missing(inbox).id == old.id)
    }
    let found = "Library/Archive/beach.jpg"
    library.nas.addPhoto(found, "a")
    library.nas.addPhoto(archive, "b")
    try await library.rescanAll()

    let first = try library.item(found)
    #expect(first.id == old.id)
    #expect(first.colorLabel == .red)
    #expect(first.dateAdded == old.dateAdded)
    #expect(!first.isMissing)
    #expect(try library.labels(archive) == [nil])
    #expect(try library.labels(inbox) == [nil])
}

@Test(arguments: ReplacementCheck.allCases, [false, true])
func photoPutBackShowsTheSameItemAgain(check: ReplacementCheck, isNewOneLabeled: Bool) async throws {
    let library = try await makeLabeledInbox()
    let old = try library.item(inbox)
    library.nas.addPhoto(inbox, "b")
    try await library.run(check)
    let new = try library.present(inbox)
    if isNewOneLabeled {
        _ = try library.catalog.database.setMediaItemColorLabel(itemID: new.id, label: .blue)
    }
    library.nas.addPhoto(inbox, "a")
    try await library.run(check)

    #expect(try library.present(inbox) == old)
    let others = try library.items(inbox).filter { $0.id != old.id }
    #expect(others.map(\.id) == (isNewOneLabeled ? [new.id] : []))
    #expect(others.allSatisfy { $0.isMissing && $0.colorLabel == .blue })
}

@Test(arguments: ReplacementCheck.allCases)
func twoLabeledPhotosThatSwapTheirNamesKeepTheirLabels(check: ReplacementCheck) async throws {
    let library = try await makeLabeledInbox()
    let second = "Library/Inbox/IMG_0002.JPG"
    library.nas.addPhoto(second, "b")
    try await library.rescanAll()
    try library.label(second, .blue)
    let ids = try [library.item(inbox).id, library.item(second).id]

    library.nas.addPhoto(inbox, "b")
    library.nas.addPhoto(second, "a")
    try await library.run(check)
    #expect(try library.present(inbox).colorLabel != .red)
    #expect(try library.present(second).colorLabel != .blue)
    try await library.rescanAll()

    #expect(try library.labels(inbox) == [.blue])
    #expect(try library.labels(second) == [.red])
    #expect(try [library.item(second).id, library.item(inbox).id] == ids)
}

@Test(arguments: ReplacementCheck.allCases)
func labeledPhotoMovedOverAnotherKeepsItsLabel(check: ReplacementCheck) async throws {
    let library = try await makeLabeledInbox()
    library.nas.addPhoto(archive, "b")
    try await library.rescanAll()
    let id = try library.item(inbox).id
    library.nas.remove(archive)
    library.nas.move(inbox, to: archive)
    try await library.run(check, in: "Library/Archive")
    try await library.rescanAll()

    #expect(try library.labels(archive) == [.red])
    #expect(try library.item(archive).id == id)
    #expect(try library.items(inbox).isEmpty)
}

@Test(arguments: ReplacementCheck.allCases, [false, true])
func labeledPhotoFirstSeenWhileItIsStillCopiedKeepsItsLabel(
    check: ReplacementCheck, isHashedMeanwhile: Bool
) async throws {
    let library = try await makeLabeledInbox()
    library.nas.remove(inbox)
    // Known to be gone, so that the connection check doesn't try to read it.
    _ = try await library.rescan("Library/Inbox", policy: .folderOpen)
    library.nas.addFile(archive, size: 50, modified: 500_000, content: "9")
    library.nas.setUnreadable(archive)
    try await library.run(check, in: "Library/Archive")
    if isHashedMeanwhile { try await library.rescanAll() }
    #expect(try library.present(archive).colorLabel == nil)

    library.nas.setUnreadable(archive, false)
    library.nas.addPhoto(archive, "a")
    try await library.run(check, in: "Library/Archive")
    try await library.rescanAll()
    #expect(try library.labels(archive) == [.red])
    #expect(try library.items(inbox).isEmpty)
}

/// The user sees photo a and labels it, while chidori already reads photo b.
@Test(arguments: ReplacementCheck.allCases)
func labelSetWhileAReplacementIsReadStaysWithThePhotoISaw(check: ReplacementCheck) async throws {
    let library = try await makeLabeledInbox()
    let database = library.catalog.database
    let seen = try database.setMediaItemColorLabel(itemID: library.item(inbox).id, label: nil)
    library.nas.addPhoto(inbox, "b")
    let once = Once()
    library.nas.setBeforeMetadata { path in
        if path == inbox { once { _ = try? database.setMediaItemColorLabels([seen], label: .blue) } }
    }
    try await library.run(check)

    #expect(try library.missing(inbox).id == seen.id)
    #expect(try library.missing(inbox).colorLabel == .blue)
    #expect(try library.present(inbox).colorLabel == nil)
}

/// The label may reach the item only after its file was compared. The label counts
/// as of now, so the photo keeps its item although the check didn't expect that.
@Test func labelSetAfterTheFingerprintWasReadIsKept() async throws {
    let library = try await makeLabeledInbox()
    let database = library.catalog.database
    let seen = try database.setMediaItemColorLabel(itemID: library.item(inbox).id, label: nil)
    library.nas.addFile(inbox, size: seen.fileSize, modified: 555_000, content: "a")
    library.nas.setAfterReading { path in
        if path == inbox { _ = try? database.setMediaItemColorLabels([seen], label: .blue) }
    }
    try await library.rescanAll()
    #expect(try library.item(inbox).id == seen.id)
    #expect(try library.item(inbox).colorLabel == .blue)
    #expect(try library.item(inbox).modifiedAt == 555_000)
}

@Test(arguments: ReplacementCheck.allCases)
func labeledPhotoWithAnotherTimeKeepsItsItem(check: ReplacementCheck) async throws {
    let library = try await makeLabeledInbox()
    let before = try library.item(inbox)
    library.nas.addFile(inbox, size: before.fileSize, modified: 555_000, content: "a")
    try await library.run(check)

    let after = try library.item(inbox)
    #expect(after.id == before.id)
    #expect(after.colorLabel == .red)
    #expect(after.modifiedAt == 555_000)
    #expect(after.contentFingerprint == before.contentFingerprint)
    #expect(after.metadata == before.metadata)
    #expect(!after.isMissing && !after.isProvisional)
}

/// Nothing is known about the old content, so it counts as another photo.
@Test(arguments: ReplacementCheck.allCases)
func labeledPhotoWithoutAFingerprintGoesMissingIfOnlyItsTimeChanges(check: ReplacementCheck) async throws {
    let library = try await makeLabeledInbox(isHashed: false)
    let before = try library.item(inbox)
    library.nas.addFile(inbox, size: before.fileSize, modified: 555_000, content: "a")
    try await library.run(check)
    #expect(try library.missing(inbox).id == before.id)
    #expect(try library.missing(inbox).colorLabel == .red)
    #expect(try library.present(inbox).colorLabel == nil)
}

/// The ways chidori notices an outage while it reads a file.
enum OutageSign: CaseIterable, Sendable {
    /// The hasher says that the volume is gone.
    case volumeError
    /// The hasher fails, and the connection check then finds nothing.
    case failedConnectionCheck
}

/// While the volume is gone, nobody knows what is there.
@Test(arguments: ReplacementCheck.allCases, OutageSign.allCases)
func labeledPhotoIsLeftAloneIfTheVolumeDisconnectsWhileItsReplacementIsRead(
    check: ReplacementCheck, sign: OutageSign
) async throws {
    let library = try await makeLabeledInbox()
    let before = try library.item(inbox)
    library.nas.addPhoto(inbox, "b")
    try await confirmation("the replacement is read") { wasRead in
        library.nas.setBeforeHash { [nas = library.nas] path in
            guard path == inbox else { return }
            wasRead()
            switch sign {
            case .volumeError:
                throw ContentHashingError.unavailable
            case .failedConnectionCheck:
                nas.setConnected(false)
                throw ContentHashingError.ioFailure(5)
            }
        }
        await #expect(throws: IndexingError.volumeDisconnected(folderID: before.folderID)) {
            try await library.run(check)
        }
    }
    #expect(try library.item(inbox) == before)
}

/// Photo c takes the place after the check has listed photo b. The size is the same.
@Test(arguments: ReplacementCheck.allCases, [false, true])
func photoThatTakesThePlaceDuringTheCheckNeverGetsTheLabel(
    check: ReplacementCheck, duringReading: Bool
) async throws {
    let library = try await makeLabeledInbox()
    library.nas.addFile(inbox, size: 197, modified: 300_000, content: "b")
    let once = Once()
    let replace: @Sendable (String) -> Void = { [nas = library.nas] path in
        guard path == inbox else { return }
        once { nas.addFile(inbox, size: 197, modified: 400_000, content: "c") }
    }
    if duringReading {
        library.nas.setAfterReading(replace)
    } else {
        library.nas.setBeforeHash(replace)
    }
    try await library.run(check)
    try await library.rescanAll()
    #expect(try library.missing(inbox).colorLabel == .red)
    #expect(try library.present(inbox).colorLabel == nil)
    library.nas.move(inbox, to: archive)
    library.nas.addPhoto(inbox, "a")
    try await library.rescanAll()
    #expect(try library.labels(inbox).contains(.red))
    #expect(try library.labels(archive) == [nil])
}

/// Photo c replaces photo b while chidori reads it. Otherwise the item would have
/// the fingerprint of one and the capture date of the other.
@Test func metadataAndFingerprintAreOfTheSameFile() async throws {
    let library = try await makeLabeledInbox()
    library.nas.addFile(archive, size: 200, modified: 300_000, content: "b")
    library.nas.setCaptureDate(3, of: archive)
    let once = Once()
    library.nas.setBeforeMetadata { [nas = library.nas] path in
        guard path == archive else { return }
        once {
            nas.addFile(archive, size: 200, modified: 400_000, content: "c")
            nas.setCaptureDate(4, of: archive)
        }
    }
    try await library.rescanAll()
    #expect(try library.item(archive).contentFingerprint == nil)

    try await library.rescanAll()
    #expect(try library.item(archive).captureDate == 4)
    #expect(try library.item(archive).contentFingerprint == fingerprint("c", size: 200))
}

/// Photo a was moved and replaced, photo d was put over an unlabeled one, and a
/// folder is gone. Every write in turn is the last one before chidori quits.
@Test func quittingAfterAnyWriteOfARescanKeepsEveryLabelOnItsPhoto() async throws {
    let gone = "Library/Third/IMG_0003.JPG"
    let other = "Library/Archive/IMG_0002.JPG"
    var writes = 0
    var isInterrupted = true
    while isInterrupted {
        try #require(writes < 100)
        let library = try await makeLabeledInbox()
        library.nas.addPhoto(other, "b")
        library.nas.addPhoto(gone, "d")
        try await library.rescanAll()
        try await library.indexEverything()
        try await library.rescanAll()
        try library.label(gone, .green)
        library.nas.move(inbox, to: archive)
        library.nas.addPhoto(inbox, "c")
        library.nas.addPhoto(other, "d")
        library.nas.remove("Library/Third")

        library.catalog.writer.setWritesLeft(writes)
        do {
            try await library.rescanAll()
            isInterrupted = false
        } catch {}
        let labeled = try library.allItems().filter { $0.colorLabel != nil }
        #expect(labeled.count == 2, "after \(writes) writes")
        #expect(labeled.first { $0.colorLabel == .red }?.modifiedAt == 97_000, "after \(writes) writes")
        #expect(labeled.first { $0.colorLabel == .green }?.modifiedAt == 100_000, "after \(writes) writes")

        library.catalog.writer.setWritesLeft(nil)
        try await library.rescanAll()
        try await library.rescanAll()
        #expect(try library.labels(archive) == [.red], "after \(writes) writes")
        #expect(try library.labels(other) == [.green], "after \(writes) writes")
        #expect(try library.labels(inbox) == [nil], "after \(writes) writes")
        writes += 1
    }
    #expect(writes > 5)
}
