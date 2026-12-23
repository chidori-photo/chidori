// Covers "Keywords follow their photo" and the scenarios after it in
// features/labeling/keywords.feature (decision 0021, section 2, and decision 0017,
// section 8). No photo here has a color label unless a test says so, because an item
// with one was safe before there were keywords.
import Testing
import ChidoriDomain
@testable import ChidoriServices
@testable import ChidoriPersistence

private let copy = "Library/Third/copy.jpg"

// MARK: - Moved, renamed or copied

@Test(arguments: ["Library/Archive/IMG_0001.JPG", "Library/Inbox/beach.jpg"])
func movedOrRenamedPhotoKeepsItsKeywords(target: String) async throws {
    let library = try await makeInboxWithKeyword()
    let old = try library.item(inbox)
    library.nas.move(inbox, to: target)
    try await library.rescanAll()

    #expect(try library.item(target).id == old.id)
    #expect(try library.names(target) == [["Rome"]])
    #expect(try library.items(inbox).isEmpty)
}

@Test func photosOfARenamedFolderKeepTheirKeywords() async throws {
    let library = try await makeInboxWithKeyword()
    let old = try library.item(inbox)
    library.nas.move("Library/Inbox", to: "Library/Summer")
    try await library.rescanAll()
    #expect(try library.names(inbox) == [["Rome"]])
    try await library.indexEverything()
    try await library.rescanAll()

    #expect(try library.item("Library/Summer/IMG_0001.JPG").id == old.id)
    #expect(try library.names("Library/Summer/IMG_0001.JPG") == [["Rome"]])
    #expect(try library.items(inbox).isEmpty)
}

/// The new item also has a label, which the missing one takes over.
@Test func movedPhotoHasTheKeywordsOfBothItems() async throws {
    let library = try await makeInboxWithKeyword()
    let old = try library.item(inbox)
    library.nas.move(inbox, to: archive)
    _ = try await library.rescan("Library/Archive", policy: .folderOpen)
    try library.give("Rome, Family", to: library.item(archive))
    try library.label(archive, .blue)
    try await library.rescanAll()

    #expect(try library.item(archive).id == old.id)
    #expect(try library.names(archive) == [["Rome", "Family"]])
    #expect(try library.labels(archive) == [.blue])
    #expect(try library.items(inbox).isEmpty)
}

/// The missing item has nothing of its own, so everything comes from the new one.
@Test func anItemWithoutKeywordsTakesOverThoseOfTheNewOne() async throws {
    let library = try MoveLibrary()
    library.nas.addFolders("Library/Inbox", "Library/Archive")
    library.nas.addPhoto(inbox, "a")
    try await library.indexEverything()
    try await library.rescanAll()
    let old = try library.item(inbox)
    library.nas.move(inbox, to: archive)
    _ = try await library.rescan("Library/Archive", policy: .folderOpen)
    try library.give("Family", to: library.item(archive))
    try await library.rescanAll()

    #expect(try library.item(archive).id == old.id)
    #expect(try library.names(archive) == [["Family"]])
    #expect(try library.item(archive).hasKeywords)
}

@Test func twoDifferentLabelsKeepBothItemsWithTheirKeywords() async throws {
    let library = try await makeInboxWithKeyword()
    try library.label(inbox, .red)
    let old = try library.item(inbox)
    library.nas.move(inbox, to: archive)
    _ = try await library.rescan("Library/Archive", policy: .folderOpen)
    try library.give("Family", to: library.item(archive))
    try library.label(archive, .blue)
    try await library.rescanAll()

    #expect(try library.missing(inbox).id == old.id)
    #expect(try library.names(inbox) == [["Rome"]])
    #expect(try library.names(archive) == [["Family"]])
    #expect(library.catalog.writer.refusedMatches == 1)
    // The rescan finished, and the next one doesn't compare them again.
    #expect(try !library.present(archive).isProvisional)
    try await library.rescanAll()
    #expect(library.catalog.writer.refusedMatches == 1)
}

@Test func aCopyHasNoKeywords() async throws {
    let library = try await makeInboxWithKeyword()
    let old = try library.item(inbox)
    library.nas.addPhoto(copy, "a")
    try await library.rescanAll()
    #expect(try library.item(inbox) == old)
    #expect(try library.names(inbox) == [["Rome"]])
    #expect(try library.names(copy) == [[]])
}

// MARK: - Replaced

@Test(arguments: ReplacementCheck.allCases, [false, true])
func photoThatReplacesOneWithKeywordsStartsEmpty(check: ReplacementCheck, isHashed: Bool) async throws {
    let library = try await makeInboxWithKeyword(isHashed: isHashed)
    let old = try library.item(inbox)
    library.nas.addPhoto(inbox, "b")
    try await library.run(check)

    let missing = try library.missing(inbox)
    #expect(missing.id == old.id)
    #expect(try library.names(missing) == ["Rome"])
    #expect(missing.fileSize == old.fileSize && missing.modifiedAt == old.modifiedAt)
    #expect(missing.contentFingerprint == old.contentFingerprint)
    let new = try library.present(inbox)
    #expect(new.modifiedAt == 98_000)
    #expect(try library.names(new).isEmpty)
    #expect(!new.hasKeywords)
}

@Test func theReportCountsAReplacedPhotoWithKeywordsAsMissing() async throws {
    let library = try await makeInboxWithKeyword()
    library.nas.addPhoto(inbox, "b")
    let report = try await library.rescan("Library/Inbox", policy: .folderOpen)
    #expect(report.newlyMissingItemCount == 1)
    #expect(report.addedItemCount == 1)
}

@Test(arguments: ReplacementCheck.allCases)
func keywordsFollowTheFirstPhotoAfterAnInboxIsRefilledThreeTimes(check: ReplacementCheck) async throws {
    let library = try await makeInboxWithKeyword()
    let old = try library.item(inbox)
    for content in "bcd" {
        library.nas.addPhoto(inbox, content)
        library.clock.advance(by: 1_000)
        try await library.run(check)
        #expect(try library.names(library.present(inbox)).isEmpty)
        #expect(try library.missing(inbox).id == old.id)
    }
    library.nas.addPhoto(archive, "a")
    library.nas.addPhoto(copy, "b")
    try await library.rescanAll()

    #expect(try library.item(archive).id == old.id)
    #expect(try library.names(archive) == [["Rome"]])
    #expect(try library.names(copy) == [[]])
    #expect(try library.names(inbox) == [[]])
}

/// The user sees photo a and gives it a keyword, while chidori already reads photo b.
@Test(arguments: ReplacementCheck.allCases)
func keywordGivenWhileAReplacementIsReadStaysWithThePhotoISaw(check: ReplacementCheck) async throws {
    let library = try MoveLibrary()
    library.nas.addFolders("Library/Inbox")
    library.nas.addPhoto(inbox, "a")
    try await library.indexEverything()
    try await library.rescanAll()
    let seen = try library.item(inbox)
    library.nas.addPhoto(inbox, "b")
    let once = Once()
    library.nas.setBeforeMetadata { path in
        if path == inbox { once { try? library.give("Rome", to: seen) } }
    }
    try await library.run(check)

    #expect(try library.missing(inbox).id == seen.id)
    #expect(try library.names(library.missing(inbox)) == ["Rome"])
    #expect(try library.names(library.present(inbox)).isEmpty)
}

@Test(arguments: ReplacementCheck.allCases)
func photoWithKeywordsAndAnotherTimeKeepsItsItem(check: ReplacementCheck) async throws {
    let library = try await makeInboxWithKeyword()
    let old = try library.item(inbox)
    library.nas.addFile(inbox, size: old.fileSize, modified: 555_000, content: "a")
    try await library.run(check)

    let after = try library.item(inbox)
    #expect(after.id == old.id)
    #expect(try library.names(after) == ["Rome"])
    #expect(after.modifiedAt == 555_000)
    #expect(after.contentFingerprint == old.contentFingerprint)
    #expect(!after.isMissing && !after.isProvisional)
}

// MARK: - Missing, and back

@Test func missingPhotosKeepTheirKeywords() async throws {
    let library = try await makeInboxWithKeyword()
    let old = try library.item(inbox)
    library.nas.remove(inbox)
    try await library.rescanAll()
    #expect(try library.missing(inbox).id == old.id)
    #expect(try library.names(inbox) == [["Rome"]])

    library.nas.remove("Library/Inbox")
    try await library.rescanAll()
    #expect(try library.folder("Library/Inbox").isMissing)
    #expect(try library.names(inbox) == [["Rome"]])
}

@Test(arguments: ReplacementCheck.allCases, [false, true])
func photoPutBackHasItsKeywordsAgain(check: ReplacementCheck, hasNewOneKeywords: Bool) async throws {
    let library = try await makeInboxWithKeyword()
    let old = try library.item(inbox)
    library.nas.addPhoto(inbox, "b")
    try await library.run(check)
    let new = try library.present(inbox)
    if hasNewOneKeywords { try library.give("Family", to: new) }
    library.nas.addPhoto(inbox, "a")
    try await library.run(check)

    #expect(try library.present(inbox) == old)
    #expect(try library.names(library.present(inbox)) == ["Rome"])
    #expect(try library.names(inbox) == (hasNewOneKeywords ? [["Rome"], ["Family"]] : [["Rome"]]))
    #expect(try library.allItems().contains { $0.id == new.id && $0.isMissing } == hasNewOneKeywords)
}

@Test func photoFoundElsewhereLaterHasItsKeywords() async throws {
    let library = try await makeInboxWithKeyword()
    let old = try library.item(inbox)
    library.nas.remove(inbox)
    try await library.rescanAll()
    try await library.rescanAll()
    library.nas.addPhoto(copy, "a")
    try await library.rescanAll()
    #expect(try library.item(copy).id == old.id)
    #expect(try library.names(copy) == [["Rome"]])
}

/// The photo was new when it got its keyword, and was gone before a rescan compared it.
@Test func aMissingPhotoWithKeywordsCountsAlthoughItWasNeverCompared() async throws {
    let library = try await makeInboxWithKeyword(isHashed: false)
    // A fingerprint alone doesn't compare it.
    let old = try library.item(inbox)
    try library.catalog.database.setContentFingerprint(
        folderID: old.folderID, canonicalKey: old.path.canonicalKey,
        fingerprint: fingerprint("a", size: old.fileSize)
    )
    library.nas.move(inbox, to: archive)
    // Opening the folder compares nothing. A scheduled rescan would, before it notices
    // that the photo is gone.
    _ = try await library.rescan("Library/Inbox", policy: .folderOpen)
    #expect(try library.missing(inbox).isProvisional)
    try await library.rescanAll()
    #expect(try library.item(archive).id == old.id)
    #expect(try library.names(archive) == [["Rome"]])
}

// MARK: - Fingerprints right away

/// The app reads the photos that a change returns. Only the new folder is checked, so
/// both items are new, have the same fingerprint and count as present.
@Test(.timeLimit(.minutes(1)))
func aPhotoThatMovesRightAfterItGotAKeywordKeepsIt() async throws {
    let library = try MoveLibrary()
    library.nas.addFolders("Library/Inbox", "Library/Archive")
    library.nas.addPhoto(inbox, "a")
    try await library.indexEverything()
    let old = try library.item(inbox)
    let change = try library.keywords.add(typed: "Rome", to: [old])
    await library.indexer.readFingerprints(ofItems: change.photos.map(\.itemID))
    await library.indexer.waitForFingerprints()
    #expect(try library.item(inbox).contentFingerprint != nil)

    library.nas.move(inbox, to: archive)
    var rescan = ScheduledRescan(newPhotosIn: [try library.folder("Library/Archive").id], since: 1)
    try await library.indexer.rescanScheduledFolders(&rescan)
    try await library.rescanAll()
    #expect(try library.item(archive).id == old.id)
    #expect(try library.names(archive) == [["Rome"]])
    #expect(try library.items(inbox).isEmpty)
}

@Test func aCheckReadsPhotosWithKeywordsFirst() async throws {
    let library = try MoveLibrary()
    let last = "Library/Inbox/3.jpg"
    library.nas.addFolders("Library/Inbox")
    for (path, content) in [("Library/Inbox/1.jpg", "a"), ("Library/Inbox/2.jpg", "b"), (last, "c")] as [(String, Character)] {
        library.nas.addPhoto(path, content)
    }
    try await library.indexEverything()
    try library.give("Rome", to: library.item(last))
    try await library.indexer.rescanScheduledFolders(hashingLimit: 1)
    #expect(try library.allItems().filter { $0.contentFingerprint != nil }.map(\.path.displayPath) == [last])
}

// MARK: - Nothing is matched

@Test func keywordsStayWithTheMissingPhotoIfThereAreSeveralCopies() async throws {
    let library = try await makeInboxWithKeyword()
    library.nas.move(inbox, to: archive)
    library.nas.addPhoto(copy, "a")
    try await library.rescanAll()
    #expect(try library.missing(inbox).hasKeywords)
    #expect(try library.names(inbox) == [["Rome"]])
    #expect(try library.names(archive) == [[]])
    #expect(try library.names(copy) == [[]])
}

@Test func keywordsStayWithSeveralMissingPhotosOfTheSameContent() async throws {
    let library = try await makeInboxWithKeyword()
    library.nas.addPhoto(copy, "a")
    try await library.rescanAll()
    try library.give("Family", to: library.item(copy))
    library.nas.remove(copy)
    library.nas.move(inbox, to: archive)
    try await library.rescanAll()
    #expect(try library.names(inbox) == [["Rome"]])
    #expect(try library.names(copy) == [["Family"]])
    #expect(try library.missingPaths() == [inbox, copy])
    #expect(try library.names(archive) == [[]])
}

@Test func keywordsStayWithAMissingPhotoWithoutAFingerprint() async throws {
    let library = try await makeInboxWithKeyword(isHashed: false)
    library.nas.move(inbox, to: archive)
    try await library.rescanAll()
    #expect(try library.missing(inbox).contentFingerprint == nil)
    #expect(try library.names(inbox) == [["Rome"]])
    #expect(try library.names(archive) == [[]])
}

// MARK: - Changes from the window

/// Matching has given the photo another place, which the window doesn't show yet.
@Test func aKeywordForAPhotoThatMovedMeanwhileIsRefused() async throws {
    let library = try await makeInboxWithKeyword()
    let shown = try library.item(inbox)
    let rome = try #require(try library.keywords.all().keywords.first)
    library.nas.move(inbox, to: archive)
    library.nas.addPhoto(inbox, "b")
    try await library.rescanAll()

    #expect(throws: CatalogError.mediaItemMoved(shown.id)) { try library.give("Family", to: shown) }
    #expect(throws: CatalogError.mediaItemMoved(shown.id)) {
        try library.keywords.remove(rome.id, from: [shown])
    }
    #expect(try library.names(archive) == [["Rome"]])
    #expect(try library.names(inbox) == [[]])
    #expect(try library.keywords.all().keywords == [rome])
}
