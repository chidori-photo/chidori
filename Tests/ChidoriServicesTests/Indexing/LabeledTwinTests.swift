// Covers what I give to twins that changed places unnoticed, in
// features/labeling/labels-and-moves.feature (decision 0017, section 8).
import Synchronization
import Testing
import ChidoriDomain
@testable import ChidoriServices
@testable import ChidoriPersistence

/// What happens between the change and the next check of all folders.
private enum UntilTheCheck: CaseIterable {
    /// The photo is read at once, as nearly always.
    case read
    /// chidori quits before that.
    case quit
    /// The photo can't be read, neither then nor by the first check.
    case unreadable
    /// The folder is opened before the photo is read.
    case opened
    case indexed
}

/// Two photos with fingerprints that changed places. A check noticed nothing, because nobody
/// had given them anything.
private func swappedTwins() async throws -> (TwinLibrary, TwinUser) {
    let twins = try await TwinLibrary("ab", labels: [:])
    twins.rearrange("ab ba")
    try await twins.library.rescanAll()
    return (twins, TwinUser(twins.library))
}

private func go(_ until: UntilTheCheck, _ twins: TwinLibrary, _ user: TwinUser) async throws {
    let library = twins.library
    switch until {
    case .read: await user.read()
    case .quit: break
    case .unreadable:
        library.nas.setBeforeHash { _ in throw ContentHashingError.permissionDenied }
        await user.read()
        try await library.rescanAll()
        library.nas.setBeforeHash(nil)
    case .opened:
        for folder in ["Library/a", "Library/b"] { _ = try await library.rescan(folder, policy: .folderOpen) }
        await user.read()
    case .indexed: try await library.indexEverything()
    }
}

/// The large photo shows the file, so the user means that one, whatever the catalog has there.
@Test(arguments: ["red", "Rome"], UntilTheCheck.allCases)
private func whatIGiveStaysOnTheFileInThatPlace(mark: String, until: UntilTheCheck) async throws {
    let (twins, user) = try await swappedTwins()
    let library = twins.library
    let id = try library.item(twins.path("a")).id
    try await user.mark(twins.path("a"), mark)
    try await go(until, twins, user)

    #expect(try library.marks(ofPhoto: "b") == [mark])
    #expect(try library.item(twins.path("a")).id == id)
    for _ in 1...2 {
        try await library.rescanAll()
        #expect(try library.marks(ofPhoto: "b") == [mark])
        #expect(try library.marks(ofPhoto: "a").isEmpty)
        #expect(try library.missingPaths().isEmpty)
    }
    #expect(try library.item(twins.path("a")).contentFingerprint == fingerprint("b", size: 200))

    // From now on it follows that photo.
    twins.rearrange("ab ba")
    try await library.rescanAll()
    #expect(try library.marks(ofPhoto: "b") == [mark])
    #expect(try library.item(twins.path("b")).id == id)
}

/// The first photo keeps what it had, and the one in the file gets only what is new.
@Test(arguments: ["green", "Rome"], UntilTheCheck.allCases)
private func whatIGiveToALabeledPhotoThatLeftIsSplit(mark: String, until: UntilTheCheck) async throws {
    let twins = try await TwinLibrary("ab", labels: [:])
    let user = TwinUser(twins.library)
    let library = twins.library
    try await user.label(twins.path("a"), .red)
    try await user.give("Italy", twins.path("a"))
    await user.read()
    twins.rearrange("ab ba")
    try await user.mark(twins.path("a"), mark)
    try await go(until, twins, user)

    for _ in 1...2 {
        try await library.rescanAll()
        #expect(try library.marks(ofPhoto: "a") == ["red", "Italy"])
        #expect(try library.marks(ofPhoto: "b") == [mark])
        #expect(try library.missingPaths().isEmpty)
    }
    #expect(try library.item(twins.path("b")).id == twins.ids["a"])
}

/// Both had something. A keyword joins what its photo has. Two labels are never merged, so
/// the older one stays with a missing item.
@Test(arguments: ["green", "Rome"])
func whatIGiveJoinsWhatThePhotoInTheFileHad(mark: String) async throws {
    let twins = try await TwinLibrary("ab", labels: ["a": .red, "b": .blue])
    let user = TwinUser(twins.library)
    twins.rearrange("ab ba")
    try await user.mark(twins.path("a"), mark)
    await user.read()
    for _ in 1...2 { try await twins.library.rescanAll() }

    #expect(try twins.library.marks(ofPhoto: "a") == ["red"])
    #expect(try twins.library.marks(ofPhoto: "b") == (mark == "green" ? ["green"] : ["blue", "Rome"]))
    #expect(try twins.library.marksOfMissingPhotos() == (mark == "green" ? ["blue"] : []))
}

/// The other photo had a keyword, and the check hasn't noticed yet that both changed places.
@Test func aTwinThatGotALabelIsStillFoundByTheKeywordOfThatPhoto() async throws {
    let twins = try await TwinLibrary("ab", labels: [:])
    let user = TwinUser(twins.library)
    try await user.give("Rome", twins.path("b"))
    await user.read()
    twins.rearrange("ab ba")
    try await user.label(twins.path("a"), .red)
    await user.read()
    for _ in 1...2 { try await twins.library.rescanAll() }
    #expect(try twins.library.marks(ofPhoto: "b") == ["red", "Rome"])
    #expect(try twins.library.marks(ofPhoto: "a").isEmpty)
    #expect(try twins.library.missingPaths().isEmpty)
}

/// Nothing is left for the photo in the file. The label is still on the wrong one, so the check
/// has to notice that as if nothing had been given.
@Test func aKeywordThatITookBackDoesNotHideTheSwap() async throws {
    let twins = try await TwinLibrary("ab", labels: ["a": .red])
    let user = TwinUser(twins.library)
    twins.rearrange("ab ba")
    try await user.give("Rome", twins.path("a"))
    _ = try await user.undo()
    try await twins.library.rescanAll()
    #expect(try twins.library.marks(ofPhoto: "a") == ["red"])
    #expect(try twins.library.marks(ofPhoto: "b").isEmpty)
}

/// Twins that have just changed places again while a check had read the first one. What the
/// check read is older than the label, so it says nothing about it.
@Test func aReadFromBeforeTheChangeProvesNothing() async throws {
    let twins = try await TwinLibrary("ab", labels: ["a": .red], isOneFolder: true)
    let library = twins.library
    let isFirst = Mutex(true)
    library.nas.setAfterReading { path in
        guard path == twins.path("a"), isFirst.withLock({ defer { $0 = false }; return $0 }) else { return }
        twins.rearrange("ab ba")
        // Without a step for undo, because this can't wait.
        #expect(throws: Never.self) {
            try library.give("Rome", to: library.present(path))
        }
    }
    try await library.rescanAll()
    library.nas.setAfterReading(nil)
    for _ in 1...2 { try await library.rescanAll() }
    #expect(try library.marks(ofPhoto: "a") == ["red"])
    #expect(try library.marks(ofPhoto: "b") == ["Rome"])
}

// MARK: - What is read

/// Until the other one is read too, the catalog has the same photo in both places. If they
/// change places again, that would hide it.
@Test(arguments: [true, false])
func theOtherPlaceIsReadToo(canBeRead: Bool) async throws {
    let (twins, user) = try await swappedTwins()
    let library = twins.library
    if !canBeRead {
        library.nas.setBeforeHash { [other = twins.path("b")] path in
            if path == other { throw ContentHashingError.permissionDenied }
        }
    }
    try await user.label(twins.path("a"), .red)
    await user.read()
    library.nas.setBeforeHash(nil)
    #expect(try library.present(twins.path("a")).contentFingerprint == fingerprint("b", size: 200))
    #expect(try library.present(twins.path("b")).contentFingerprint == fingerprint(canBeRead ? "a" : "b", size: 200))

    twins.rearrange("ab ba")
    for _ in 1...2 {
        try await library.rescanAll()
        #expect(try library.marks(ofPhoto: "a").isEmpty)
        // If it couldn't be read, the photo there counts as an old one, and those get nothing
        // from a missing item. The label stays with that, and never gets onto the other photo.
        #expect(try library.marks(ofPhoto: "b") == (canBeRead ? ["red"] : []))
        #expect(try library.marksOfMissingPhotos() == (canBeRead ? [] : ["red"]))
    }
}

/// chidori quit before it looked at the photo, so the check does.
@Test func aCheckReadsNoLabeledPhotoWithoutATwinAgain() async throws {
    let twins = try await TwinLibrary("ab", labels: [:])
    let library = twins.library
    library.nas.addFile("Library/One/alone.jpg", size: 300, modified: 5_000, content: "d")
    try await library.rescanAll()
    twins.recordReads()
    try library.label("Library/One/alone.jpg")
    try await library.rescanAll()
    #expect(twins.reads.takeAll().isEmpty)
    #expect(try library.item("Library/One/alone.jpg").unreadChange == nil)
}

/// Only a photo with a twin is read once more when it gets something, and nothing is written
/// about it if it is still the same.
@Test func onlyAPhotoWithATwinIsReadOnceMore() async throws {
    let twins = try await TwinLibrary("ab", labels: [:])
    let library = twins.library
    library.nas.addFile("Library/One/alone.jpg", size: 300, modified: 5_000, content: "d")
    library.nas.addFile("Library/One/original.jpg", size: 400, modified: 5_000, content: "e")
    library.nas.addFile("Library/One/copy.jpg", size: 400, modified: 5_000, content: "e")
    try await library.rescanAll()
    let user = TwinUser(library)
    twins.recordReads()
    library.nas.setBeforeMetadata { Issue.record("read the metadata of \($0)") }
    for path in ["Library/One/alone.jpg", "Library/One/original.jpg"] { try await user.label(path, .red) }
    await user.read()
    #expect(twins.reads.takeAll().isEmpty)

    let before = try library.item(twins.path("a"))
    try await user.label(twins.path("a"), .red)
    await user.read()
    #expect(twins.reads.takeAll() == [twins.path("a")])
    #expect(try library.item(twins.path("a")) == before.withColorLabel(.red))
    try await user.give("Rome", twins.path("a"))
    await user.read()
    #expect(twins.reads.takeAll() == [twins.path("a")])
    // Taking something away reads nothing.
    try await user.label(twins.path("a"), nil)
    await user.read()
    #expect(twins.reads.takeAll().isEmpty)
}

// MARK: - Undo

/// Undo gives a label back to a photo and not to a place. The next check brings it there.
@Test func undoGivesTheLabelBackToItsPhotoAndNotToItsPlace() async throws {
    let twins = try await TwinLibrary("ab", labels: [:])
    let user = TwinUser(twins.library)
    let library = twins.library
    try await user.label(twins.path("a"), .red)
    await user.read()
    try await user.label(twins.path("a"), nil)
    twins.rearrange("ab ba")
    try await library.rescanAll()

    #expect(try await user.undo() == 0)
    await user.read()
    try await library.rescanAll()
    #expect(try library.marks(ofPhoto: "a") == ["red"])
    #expect(try library.marks(ofPhoto: "b").isEmpty)
}

/// Right after I labeled the file in that place, undo takes the label away again. Older steps
/// were for the photo that was there before, so they are left out.
@Test func undoAfterTheItemTookThePhotoInTheFile() async throws {
    let twins = try await TwinLibrary("ab", labels: [:])
    let user = TwinUser(twins.library)
    let library = twins.library
    try await user.label(twins.path("a"), .red)
    await user.read()
    try await user.label(twins.path("a"), nil)
    twins.rearrange("ab ba")
    try await user.label(twins.path("a"), .green)
    await user.read()
    #expect(try library.marks(ofPhoto: "b") == ["green"])

    #expect(try await user.undo() == 0)
    #expect(try library.marks(ofPhoto: "b").isEmpty)
    #expect(try await user.undo() == 1)
    for _ in 1...2 {
        #expect(try library.marks(ofPhoto: "a").isEmpty && library.marks(ofPhoto: "b").isEmpty)
        try await library.rescanAll()
    }
}

/// The step after the swap was for the other photo, which is another item now.
@Test func undoAfterASplitNeverGivesOnePhotoWhatTheOtherHad() async throws {
    let twins = try await TwinLibrary("ab", labels: [:])
    let user = TwinUser(twins.library)
    let library = twins.library
    try await user.label(twins.path("a"), .red)
    await user.read()
    twins.rearrange("ab ba")
    try await user.label(twins.path("a"), .green)
    try await user.give("Rome", twins.path("a"))
    try await user.label(twins.path("a"), nil)
    await user.read()
    try await library.rescanAll()
    // I removed the label that I saw, so none of them has one.
    #expect(try library.marks(ofPhoto: "a").isEmpty)
    #expect(try library.marks(ofPhoto: "b") == ["Rome"])

    for _ in 1...3 { #expect(try await user.undo() == 1) }
    #expect(try library.marks(ofPhoto: "a").isEmpty)
    #expect(try library.marks(ofPhoto: "b") == ["Rome"])
}

@Test func undoAfterASplitStillReachesTheFirstPhoto() async throws {
    let twins = try await TwinLibrary("ab", labels: [:])
    let user = TwinUser(twins.library)
    let library = twins.library
    try await user.label(twins.path("a"), .red)
    await user.read()
    twins.rearrange("ab ba")
    try await user.give("Rome", twins.path("a"))
    await user.read()
    try await library.rescanAll()
    #expect(try await user.undo() == 1)
    #expect(try await user.undo() == 0)
    #expect(try library.marks(ofPhoto: "a").isEmpty)
    #expect(try library.marks(ofPhoto: "b") == ["Rome"])
}

/// The label was gone again before the photo was read, so nothing changes. Undo gives it back
/// to the file that I saw then.
@Test func aLabelThatIRemovedBeforeTheReadComesBackToThatFile() async throws {
    let (twins, user) = try await swappedTwins()
    let library = twins.library
    let before = try library.item(twins.path("a")).contentFingerprint
    try await user.label(twins.path("a"), .red)
    try await user.label(twins.path("a"), nil)
    await user.read()
    #expect(try library.item(twins.path("a")).contentFingerprint == before)

    #expect(try await user.undo() == 0)
    await user.read()
    for _ in 1...2 { try await library.rescanAll() }
    #expect(try library.marks(ofPhoto: "b") == ["red"])
    #expect(try library.marks(ofPhoto: "a").isEmpty)
}
