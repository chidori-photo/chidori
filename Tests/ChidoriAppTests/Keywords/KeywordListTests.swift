// Scenarios: features/labeling/keyword-list.feature
#if DEBUG
import AppKit
import SwiftUI
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

@MainActor
private func makeModel(adding typed: String = "") async throws -> (AppModel, KeywordCatalogProbe) {
    let (model, probe) = try makeKeywordModel()
    if !typed.isEmpty { try model.createKeywords(typed) }
    model.expandsKeywordList = true
    await model.readKeywordTree()
    return (model, probe)
}

@MainActor
private extension AppModel {
    var paths: [String] { keywordList.rows.map(\.path) }

    func readMarks() async { await readKeywords(of: itemsForKeywords) }

    func marks(_ paths: [String]) throws -> [KeywordMark?] {
        try paths.map { keywordList.marks?.mark(of: try keywordID($0)) }
    }

    func clickMark(_ path: String) async throws {
        pressBox(of: try keywordID(path))
        await newestChange?.value
    }

    var highlightedPath: String? { keywordList.highlightedRow?.path }
}

private let threePhotos = ["beach.jpg", "sunset.jpg", "forest.jpg"]

// MARK: - The tree

@MainActor
@Test func theListHasAllKeywordsAsATree() async throws {
    let (model, _) = try await makeModel(adding: "10, 2, Italy > Lazio > Latina")
    #expect(model.paths == ["2", "10", "Family", "Italy"])
    #expect(model.keywordList.rows.map(\.isOpen) == [nil, nil, nil, false])
    model.keywordList.setOpen(true, try model.keywordID("Italy"))
    #expect(model.paths == ["2", "10", "Family", "Italy", "Italy > Lazio", "Italy > Rome"])
    #expect(model.keywordList.rows.map(\.depth) == [0, 0, 0, 0, 1, 1])
    #expect(model.keywordList.rows.map(\.name).last == "Rome")
    model.keywordList.setOpen(true, try model.keywordID("Italy > Lazio"))
    model.keywordList.setOpen(false, try model.keywordID("Italy"))
    #expect(model.paths == ["2", "10", "Family", "Italy"])
    // What was open inside it is open again.
    model.keywordList.setOpen(true, try model.keywordID("Italy"))
    #expect(model.paths.contains("Italy > Lazio > Latina"))
}

@MainActor
@Test func typingShowsWhatFitsAlsoInsideClosedKeywords() async throws {
    let (model, _) = try await makeModel(adding: "Café, Italy > Lazio > Latina")
    let before = model.keywordList.rows
    model.keywordList.text = "ROM"
    #expect(model.paths == ["Italy", "Italy > Rome"])
    #expect(model.keywordList.rows.allSatisfy { $0.isOpen == nil }, "there is nothing to open")
    model.keywordList.text = "cafe"
    #expect(model.paths == ["Café"])
    model.keywordList.text = "latina"
    #expect(model.paths == ["Italy", "Italy > Lazio", "Italy > Lazio > Latina"])
    // The whole text counts. The signs that separate keywords in the other field don't here.
    for text in ["xyz", "a, Ital", "Italy,", "x > rom"] {
        model.keywordList.text = text
        #expect(model.paths == [], "\(text)")
    }
    model.keywordList.text = " "
    #expect(model.keywordList.rows == before)
    model.keywordList.text = ""
    #expect(model.keywordList.rows == before)
}

@MainActor
@Test func theListFollowsNewKeywordsAndUndo() async throws {
    let (model, _) = try await makeModel()
    try model.select(["harbor.jpg"])
    await model.addKeywords("Boats")
    // What the panel does when the keywords have changed.
    await model.readMarks()
    #expect(model.paths == ["Boats", "Family", "Italy"])
    #expect(try model.marks(["Boats"]) == [.onAll])
    await model.takeBack(.undo).value
    await model.readMarks()
    #expect(model.paths == ["Family", "Italy"])
}

/// Going through photos or typing never reads all keywords, only what is selected.
@MainActor
@Test func neitherAnotherPhotoNorALetterReadsAllKeywords() async throws {
    let (model, probe) = try await makeModel()
    try #require(probe.treeReads == [false])
    for name in threePhotos {
        try model.select([name])
        await model.readMarks()
        #expect(model.keywordList.marks != nil)
    }
    for text in ["r", "ro", "rom", ""] { model.keywordList.text = text }
    #expect(probe.treeReads.count == 1)
    // A keyword that isn't known yet needs its name.
    try model.createKeywords("Boats")
    try model.select(["missing.jpg"])
    await model.readMarks()
    #expect(probe.treeReads.count == 2)
    #expect(model.shownKeywords?.entries?.map(\.path) == ["Boats"])
    #expect(model.paths.contains("Boats"))
    // So does whatever the user changed, and the panel uses that tree.
    await model.addKeywords("Sea")
    let reads = probe.treeReads.count
    await model.readMarks()
    #expect(probe.treeReads.count == reads)
}

/// One read of all keywords for a change, shared with the panel.
@MainActor
@Test func aChangeReadsAllKeywordsOnceAndThePanelUsesIt() async throws {
    let (model, probe) = try await makeModel()
    try model.select(["harbor.jpg"])
    await model.readMarks()
    let reads = probe.treeReads.count
    model.changeSelectedKeyword(.add([.new(KeywordPath(try KeywordName("Boats")), inside: nil)]))
    await model.newestChange?.value
    #expect(probe.treeReads.count == reads + 1)
    await model.readMarks()
    #expect(probe.treeReads.count == reads + 1)
    #expect(model.paths.contains("Boats"))
}

/// New keywords are in the panel's tree at once, before the read after the change answers.
@MainActor
@Test func newKeywordsAppearInThePanelTreeBeforeTheReadEnds() async throws {
    let (model, probe) = try await makeModel()
    try model.select(["harbor.jpg"])
    await model.readMarks()
    let gate = AppTestGate()
    defer { gate.open() }
    let reads = probe.treeReads.count
    probe.blockNextTreeRead(with: gate)
    model.changeSelectedKeyword(.add([.new(KeywordPath(try KeywordName("Boats")), inside: nil)]))
    await waitUntil { probe.treeReads.count == reads + 1 }
    #expect(model.paths.contains("Boats"), "before the read answers")
    #expect(model.keywordTree?.suggestions(for: "Boats").contains { $0.name.text == "Boats" } == true)
    gate.open()
    await model.newestChange?.value
    #expect(model.paths.contains("Boats"))
    #expect(probe.treeReads.count == reads + 1)
}

/// The next change waits until the read after a keywords change has an answer.
@MainActor
@Test func theNextChangeWaitsForTheReadOfAllKeywords() async throws {
    let (model, probe) = try await makeModel()
    try model.select(["harbor.jpg"])
    model.filterByKeyword(try model.keywordID("Family"))
    await model.waitForFilter()
    await model.readMarks()
    let gate = AppTestGate()
    defer { gate.open() }
    let reads = probe.treeReads.count
    probe.blockNextTreeRead(with: gate)
    model.changeSelectedKeyword(.add([.new(KeywordPath(try KeywordName("Boats")), inside: nil)]))
    await waitUntil { probe.treeReads.count == reads + 1 }
    model.changeSelectedKeyword(.add([.new(KeywordPath(try KeywordName("Sea")), inside: nil)]))
    await model.leaveTurns()
    #expect(model.keywordRevision == 1, "the filter waits for its read before the next change")
    gate.open()
    await model.newestChange?.value
    #expect(model.keywordRevision == 2)
    #expect(model.paths.contains("Sea"))
}

/// A slow read from before another change cannot replace the newer tree.
@MainActor
@Test func aSlowReadFromBeforeAnotherChangeIsDropped() async throws {
    let (model, probe) = try await makeModel()
    try model.select(["harbor.jpg"])
    await model.readMarks()
    let gate = AppTestGate()
    defer { gate.open() }
    let reads = probe.treeReads.count
    probe.blockNextTreeRead(with: gate)
    let slowRead = Task { await model.readKeywordTree(force: true) }
    await waitUntil { probe.treeReads.count == reads + 1 }
    model.changeSelectedKeyword(.add([.new(KeywordPath(try KeywordName("Boats")), inside: nil)]))
    await model.newestChange?.value
    #expect(probe.treeReads.count == reads + 2)
    #expect(model.paths.contains("Boats"))
    gate.open()
    await slowRead.value
    #expect(model.paths.contains("Boats"), "the older read is dropped")
    #expect(!model.keywordList.couldNotRead)
}

/// The panel and a badge's tooltip often ask while the read after a change still runs.
@MainActor
@Test func thePanelAndATooltipShareTheReadAfterAChange() async throws {
    let (model, probe) = try await makeModel()
    try model.select(["harbor.jpg"])
    await model.readMarks()
    let harbor = try #require(model.selectedItem?.id)
    let gate = AppTestGate()
    defer { gate.open() }
    let reads = probe.treeReads.count
    probe.blockNextTreeRead(with: gate)
    model.changeSelectedKeyword(.add([.new(KeywordPath(try KeywordName("Boats")), inside: nil)]))
    await waitUntil { probe.treeReads.count == reads + 1 }
    let panel = Task { await model.readMarks() }
    let tooltip = Task { await model.keywordPaths(ofItem: harbor) }
    await model.leaveTurns()
    gate.open()
    await model.newestChange?.value
    await panel.value
    #expect(await tooltip.value == ["Boats"])
    #expect(model.shownKeywords?.entries?.map(\.path) == ["Boats"])
    #expect(probe.treeReads.count == reads + 1)
}

/// Keywords change while the text that the user typed is looked up.
@MainActor
@Test func theKeywordsReadForATypedTextDontReplaceNewerOnes() async throws {
    let (model, probe) = try await makeModel()
    let environment = try #require(model.environment)
    try model.select(["harbor.jpg"])
    let gate = AppTestGate()
    defer { gate.open() }
    let reads = probe.treeReads.count
    probe.blockNextTreeRead(with: gate)
    // For ⇧K, so that the text itself changes no photo.
    model.startChoosingKeyword()
    model.keywordEntry.text = "Family"
    model.addKeywordText()
    await waitUntil { probe.treeReads.count == reads + 1 }
    let italy = try model.keywordID("Italy")
    _ = try await model.changePhotos(using: environment) { try $0.renameKeyword(italy, to: "Italia") }
    model.keywordRevision += 1
    let newReads = probe.treeReads.count
    await model.readMarks()
    try #require(probe.treeReads.count == newReads + 1)
    try #require(model.paths == ["Family", "Italia"])
    gate.open()
    await model.newestChange?.value
    #expect(model.chosenKeyword?.path == "Family")
    #expect(model.paths == ["Family", "Italia"])
    await model.readMarks()
    #expect(model.paths == ["Family", "Italia"])
}

/// The failure is about the keywords before the change. The next read finds out about those now.
@MainActor
@Test func aSlowReadFromBeforeAChangeThatFailsSaysNothing() async throws {
    let (model, probe) = try await makeModel()
    let gate = AppTestGate()
    defer { gate.open() }
    let reads = probe.treeReads.count
    probe.setTreeFails(true)
    probe.blockNextTreeRead(with: gate)
    let slowRead = Task { await model.readKeywordTree() }
    await waitUntil { probe.treeReads.count == reads + 1 }
    model.keywordRevision += 1
    gate.open()
    await slowRead.value
    #expect(!model.keywordList.couldNotRead)
    #expect(model.keywordTreeReads.task == nil, "no read is running")
}

/// Whoever asks after the older read ended still waits for the newer one.
@MainActor
@Test func theEndOfAnOlderReadLeavesTheNewerOneRunning() async throws {
    let (model, probe) = try await makeModel()
    let (older, newer) = (AppTestGate(), AppTestGate())
    defer {
        older.open()
        newer.open()
    }
    let reads = probe.treeReads.count
    probe.blockNextTreeRead(with: older)
    let olderRead = Task { await model.readKeywordTree() }
    await waitUntil { probe.treeReads.count == reads + 1 }
    try model.createKeywords("Boats")
    model.keywordRevision += 1
    probe.blockNextTreeRead(with: newer)
    let newerRead = Task { await model.readKeywordTree(force: false) }
    await waitUntil { probe.treeReads.count == reads + 2 }
    older.open()
    await olderRead.value
    let next = Task {
        await model.readKeywordTree(force: false)
        return model.paths
    }
    await model.leaveTurns()
    newer.open()
    #expect(await next.value == ["Boats", "Family", "Italy"])
    await newerRead.value
    #expect(probe.treeReads.count == reads + 2)
    #expect(model.keywordTreeReads.task == nil, "no read is running")
}

/// The read after a change isn't tried again by itself, so the panel's is the next try.
@MainActor
@Test func thePanelReadsAllKeywordsAgainAfterAFailedRead() async throws {
    let (model, probe) = try await makeModel()
    try model.select(["harbor.jpg"])
    await model.readMarks()
    try model.createKeywords("Boats")
    probe.setTreeFails(true)
    model.keywordRevision += 1
    await model.readKeywordTree(force: false)
    try #require(model.keywordList.couldNotRead)
    probe.setTreeFails(false)
    let reads = probe.treeReads.count
    await model.readMarks()
    #expect(probe.treeReads.count == reads + 1)
    #expect(!model.keywordList.couldNotRead)
    #expect(model.paths == ["Boats", "Family", "Italy"])
}

/// A read that fails keeps the old names.
@MainActor
@Test func aFailedReadKeepsTheOldNames() async throws {
    let (model, probe) = try await makeModel()
    #expect(model.paths.contains("Family"))
    probe.setTreeFails(true)
    model.keywordRevision += 1
    await model.readKeywordTree(force: false)
    #expect(model.keywordList.couldNotRead)
    #expect(model.paths.contains("Family"))
}

// MARK: - The marks

@MainActor
@Test func aMarkSaysHowManyOfThePhotosHaveAKeyword() async throws {
    let (model, _) = try await makeModel(adding: "Boats")
    let paths = ["Family", "Italy > Rome", "Boats"]
    try model.select(threePhotos)
    #expect(try model.marks(paths) == [nil, nil, nil], "not known yet")
    await model.readMarks()
    #expect(try model.marks(paths) == [.onAll, .onSome, .onNone])
    let marks = try #require(model.keywordList.marks)
    #expect(try paths.map { marks.text(of: try model.keywordID($0)) } == [
        "On all 3 photos and videos", "On 1 of 3 photos and videos", "On none of 3 photos and videos",
    ])

    // Never those of the photos before.
    try model.select(["beach.jpg"])
    #expect(model.keywordList.marks == nil)
    await model.readMarks()
    #expect(try model.marks(paths) == [.onAll, .onAll, .onNone])
    let one = try #require(model.keywordList.marks)
    #expect(try paths.map { one.text(of: try model.keywordID($0)) } == ["Added", "Added", "Not added"])
    model.selectItem(nil)
    await model.readMarks()
    #expect(model.keywordList.marks == nil)
}

@MainActor
@Test func aMarkSaysThatOnlyAKeywordInsideIsOnThePhotos() async throws {
    let (model, _) = try await makeModel(adding: "Places > Spain")
    try model.select(["beach.jpg", "sunset.jpg"])
    await model.addKeywords("Places > Portugal > Lisbon > Alfama")
    try model.select(threePhotos)
    await model.readMarks()
    let above = ["Places", "Places > Portugal", "Places > Portugal > Lisbon"]
    #expect(try model.marks(above) == [.onlyInside, .onlyInside, .onlyInside])
    #expect(try model.marks(["Places > Portugal > Lisbon > Alfama", "Places > Spain"]) == [.onSome, .onNone])
    func text(_ path: String) throws -> String? {
        model.keywordList.marks?.text(of: try model.keywordID(path))
    }
    #expect(try text("Places") == "On none of 3 photos and videos, but 2 of them have a keyword inside it")
    #expect(try text("Italy") == "On none of 3 photos and videos, but 1 of them has a keyword inside it")

    // Spain can be on one of the two with Alfama or on the third, and only the catalog knows.
    try model.select(["beach.jpg"])
    await model.addKeywords("Places > Spain")
    try model.select(threePhotos)
    await model.readMarks()
    #expect(try text("Places") == "On none of 3 photos and videos, but keywords inside it are")
    #expect(try text("Places > Portugal") == "On none of 3 photos and videos, but 2 of them have a keyword inside it")
    // More than all of them can't have one.
    try await model.clickMark("Places > Spain")
    await model.readMarks()
    #expect(try text("Places") == "On none of 3 photos and videos, but all of them have a keyword inside it")

    try model.select(["beach.jpg"])
    await model.readMarks()
    #expect(try text("Places") == "Not added, but a keyword inside it is")

    // A click is about the keyword itself. Its own mark comes first then.
    try model.select(threePhotos)
    await model.readMarks()
    try await model.clickMark("Places > Portugal")
    #expect(try model.savedKeywords(of: threePhotos).allSatisfy { $0.contains("Places > Portugal") })
    await model.readMarks()
    #expect(try model.marks(above) == [.onlyInside, .onAll, .onlyInside])
}

@MainActor
@Test func theMarkForWhatIsInsideFollowsMyChanges() async throws {
    let (model, _) = try await makeModel()
    try model.select(["harbor.jpg"])
    func mark(_ path: String = "Italy") async throws -> KeywordMark? {
        await model.readMarks()
        return try model.marks([path])[0]
    }
    #expect(try await mark() == .onNone)
    await model.addKeywords("Italy > Pisa")
    #expect(try await mark() == .onlyInside)
    try await model.clickMark("Italy > Pisa")
    #expect(try await mark() == .onNone)
    await model.takeBack(.undo).value
    #expect(try await mark() == .onlyInside)
    await model.takeBack(.undo).value
    #expect(try await mark() == .onNone)
    try model.select(["beach.jpg"])
    #expect(try await mark() == .onlyInside)
    // The panel learns of these keywords only when it reads those of a photo that has them.
    try model.createKeywords("Boats > Ferry")
    try model.select(["missing.jpg"])
    #expect(try await mark("Boats") == .onlyInside)
}

@MainActor
@Test func inLoupeViewTheMarksAreAboutAllSelectedPhotos() async throws {
    let (model, _) = try await makeModel()
    try model.select(["beach.jpg", "sunset.jpg"])
    await model.readMarks()
    let marks = try model.marks(["Italy > Rome", "Family"])
    model.openLoupe()
    model.stepToPhoto(forward: true)
    #expect(try model.marks(["Italy > Rome", "Family"]) == marks, "they stay, without reading again")
    try await model.clickMark("Italy > Rome")
    #expect(try model.savedKeywords(of: ["beach.jpg", "sunset.jpg"])
        == [["Family", "Italy > Rome"], ["Family", "Italy > Rome"]])
    await model.readMarks()
    try await model.clickMark("Italy > Rome")
    #expect(try model.savedKeywords(of: ["beach.jpg", "sunset.jpg"]) == [["Family"], ["Family"]])
}

@MainActor
@Test func aClickOnTheMarkAddsAKeywordOrRemovesIt() async throws {
    let (model, _) = try await makeModel()
    try model.select(threePhotos)
    model.seePhotos()
    await model.readMarks()
    try await model.clickMark("Italy > Rome")
    #expect(try model.savedKeywords(of: threePhotos) == Array(repeating: ["Family", "Italy > Rome"], count: 3))
    #expect(model.spokenText?.text == "2 photos and videos got “Rome”")
    await model.readMarks()
    #expect(try model.marks(["Italy > Rome"]) == [.onAll])
    try await model.clickMark("Italy > Rome")
    #expect(try model.savedKeywords(of: threePhotos) == Array(repeating: ["Family"], count: 3))
    // Each click is one step to undo.
    await model.takeBack(.undo).value
    await model.takeBack(.undo).value
    #expect(try model.savedKeywords(of: threePhotos) == [["Family", "Italy > Rome"], ["Family"], ["Family"]])
}

/// The marks can be out of date until the panel has read the keywords again. A click never
/// does the opposite of what the mark that I clicked on says.
@MainActor
@Test func aSecondClickOnAnOutdatedMarkChangesNothing() async throws {
    let (model, _) = try await makeModel()
    try model.select(threePhotos)
    await model.readMarks()
    let rome = try model.keywordID("Italy > Rome")
    try #require(try model.marks(["Italy > Rome"]) == [.onSome])
    // The first change is still running.
    model.pressBox(of: rome)
    try await model.clickMark("Italy > Rome")
    #expect(try model.savedKeywords(of: threePhotos) == Array(repeating: ["Family", "Italy > Rome"], count: 3))
    #expect(try model.marks(["Italy > Rome"]) == [.onSome], "it wasn't read again")
    // It is done, but the mark is the old one.
    try await model.clickMark("Italy > Rome")
    #expect(try model.savedKeywords(of: threePhotos) == Array(repeating: ["Family", "Italy > Rome"], count: 3))
}

@MainActor
@Test func aClickRightAfterUndoRemovesNothing() async throws {
    let (model, _) = try await makeModel()
    try model.select(threePhotos)
    await model.readMarks()
    try await model.clickMark("Family")
    await model.readMarks()
    try #require(try model.marks(["Family"]) == [.onNone])
    model.takeBack(.undo)
    try await model.clickMark("Family")
    #expect(try model.savedKeywords(of: threePhotos) == [["Family", "Italy > Rome"], ["Family"], ["Family"]])
}

/// The question, the refusal and the locked photos are those of the field.
@MainActor
@Test func aMarkFollowsTheRulesForAllChanges() async throws {
    let folder = try await LargeFolder(names: ["a.jpg", "b.jpg", "c.jpg"])
    defer { folder.remove() }
    let model = folder.model
    let ids = try #require(model.folderContents?.snapshot.itemIDs)
    model.selectItem(ids[0])
    await model.addKeywords("Boats")
    // Taking it away from those that nobody scrolled to is asked about, and giving it isn't.
    model.selectAllItems(activating: nil)
    await model.readMarks()
    try await model.clickMark("Boats")
    #expect(model.keywordsToConfirm == nil)
    await model.readMarks()
    try await model.clickMark("Boats")
    #expect(model.keywordsToConfirm?.title == "Remove “Boats” from 3 photos and videos?")
    model.keywordsToConfirm = nil
    await model.takeBack(.undo).value

    // Another photo takes the place of one without a keyword, which the window has loaded.
    model.selectItem(ids[1])
    await model.readMarks()
    folder.fileSystem.setListing(
        [LargeFolder.file("a.jpg"), LargeFolder.file("b.jpg", modifiedAt: 9_000), LargeFolder.file("c.jpg")],
        at: LargeFolder.photosPath)
    _ = try await folder.environment.indexer.rescanFolder(folder.photos.id, policy: .folderOpen)
    try await model.clickMark("Boats")
    #expect(model.keywordError == .notAdded(["Boats"], .itemMoved))
}

/// Return does nothing that a click couldn't do, and says why.
@MainActor
@Test func withoutAMarkNothingChanges() async throws {
    let (model, probe) = try await makeModel()
    model.showsRightPanel = true
    model.selectItem(nil)
    try await model.clickMark("Family")
    #expect(model.keywordError == .nothingSelected)

    try model.select(["beach.jpg"])
    try await model.clickMark("Family")
    #expect(model.keywordError == .marksNotRead)
    probe.setFails(true)
    await model.readMarks()
    try await model.clickMark("Family")
    #expect(model.keywordError == .failed)
    model.selection = MediaSelection(Set(1...Int64(AppModel.labelLimit + 1)), activeID: 1)
    try await model.clickMark("Family")
    #expect(model.keywordError == .tooManyItems(AppModel.labelLimit + 1))
    probe.setFails(false)
    #expect(try model.savedKeywords(of: ["beach.jpg"]) == [["Family", "Italy > Rome"]])
}

@MainActor
@Test func aKeywordThatIsGoneByNowIsNamed() async throws {
    let (model, _) = try await makeModel()
    try model.select(["harbor.jpg"])
    await model.addKeywords("Boats")
    await model.readMarks()
    let boats = try model.keywordID("Boats")
    model.takeBack(.undo)
    model.pressBox(of: boats)
    await model.newestChange?.value
    #expect(model.keywordError == .notRemoved(["Boats"], .keywordNotFound))
}

/// It goes with Update, and the next photo becomes the active one, as after any other change.
@MainActor
@Test func aPhotoThatLosesTheKeywordOfTheFilterInTheListStaysUntilUpdate() async throws {
    let (model, _) = try await makeModel()
    model.filterByKeyword(try model.keywordID("Family"))
    await model.waitForFilter()
    let photos = try #require(model.folderContents?.snapshot.itemIDs)
    model.selectItem(photos[0])
    await model.readMarks()
    try await model.clickMark("Family")
    #expect(model.folderContents?.snapshot.itemIDs == photos && model.selectedItemID == photos[0])
    await model.updateFilteredPhotos(after: .keywords)
    #expect(model.folderContents?.snapshot.itemIDs == Array(photos.dropFirst()))
    #expect(model.selectedItemID == photos[1])
}

// MARK: - The filter

@MainActor
@Test func iFilterByOneKeyword() async throws {
    let (model, _) = try await makeModel()
    let all = try #require(model.folderContents?.snapshot.count)
    model.filterByKeyword(try model.keywordID("Italy"))
    await model.waitForFilter()
    #expect(model.folderContents?.items.map(\.displayName) == ["beach.jpg"], "Rome is in Italy")
    #expect(FilterText.summary(model.namedFilter, in: model.keywordTree, labels: .colors) == "Italy")
    model.toggleFilterLabel(.yellow)
    model.filterByKeyword(try model.keywordID("Family"))
    #expect(model.filtering.chosen == MediaFilter(keywordIDs: [try model.keywordID("Family")], labels: [.yellow]))
    model.filterByKeyword(try model.keywordID("Family"))
    #expect(model.filtering.chosen == MediaFilter(labels: [.yellow]))
    model.toggleFilterLabel(.yellow)
    await model.waitForFilter()
    #expect(model.folderContents?.snapshot.count == all)
}

// MARK: - The keyboard

@MainActor
@Test func theArrowKeysGoThroughTheTree() async throws {
    let (model, _) = try await makeModel()
    try model.select(["beach.jpg"])
    await model.readMarks()
    #expect(!model.stepInKeywordList(into: true), "the key is for the text")
    #expect(model.moveInKeywordList(forward: true))
    #expect(model.highlightedPath == "Family")
    #expect(model.spokenText?.text == "Family, Added, 1 of 2")
    _ = model.stepInKeywordList(into: true)
    #expect(model.highlightedPath == "Family", "nothing is inside it")
    _ = model.moveInKeywordList(forward: true)
    #expect(model.spokenText?.text == "Italy, Not added, but a keyword inside it is, closed, 2 of 2")
    _ = model.moveInKeywordList(forward: true)
    #expect(model.highlightedPath == "Italy", "it is the last one")
    _ = model.stepInKeywordList(into: true)
    #expect(model.paths == ["Family", "Italy", "Italy > Rome"])
    #expect(model.spokenText?.text == "Italy, Not added, but a keyword inside it is, open, 2 of 3")
    _ = model.stepInKeywordList(into: true)
    #expect(model.highlightedPath == "Italy > Rome")
    _ = model.stepInKeywordList(into: false)
    #expect(model.highlightedPath == "Italy")
    _ = model.stepInKeywordList(into: false)
    #expect(model.paths == ["Family", "Italy"])
    // Hiding the highlighted one with the mouse.
    _ = model.stepInKeywordList(into: true)
    _ = model.stepInKeywordList(into: true)
    model.keywordList.setOpen(false, try model.keywordID("Italy"))
    #expect(model.highlightedPath == nil && model.keywordList.highlighted == nil)
    // Up from the first one, nothing is chosen.
    _ = model.moveInKeywordList(forward: true)
    _ = model.moveInKeywordList(forward: false)
    #expect(model.keywordList.highlighted == nil)
    // Another text shows others. Italy is still there, but nobody chose it again.
    _ = model.moveInKeywordList(forward: true)
    _ = model.moveInKeywordList(forward: true)
    try #require(model.highlightedPath == "Italy")
    model.keywordList.text = "rom"
    #expect(model.keywordList.highlighted == nil)
    _ = model.moveInKeywordList(forward: true)
    #expect(!model.stepInKeywordList(into: false), "it moves in the text")
}

@MainActor
@Test func theSectionIsAsILeftIt() throws {
    let name = "KeywordListTests-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: name))
    defer { defaults.removePersistentDomain(forName: name) }
    let first = AppModel(loupeDefaults: defaults)
    #expect(first.expandsKeywordList)
    first.expandsKeywordList = false
    let second = AppModel(loupeDefaults: defaults)
    #expect(!second.expandsKeywordList && second.expandsKeywording)
}

// MARK: - In the window

extension HostedApp {
    var keywordListField: NSTextField? { keywordFieldNamed("Find Keywords") }

    var isInKeywordList: Bool {
        keywordListField?.currentEditor().map { $0 === window.firstResponder } ?? false
    }

    /// What VoiceOver reads after the name of a button in the panel, if anything.
    func markValue(_ path: String) throws -> String? {
        try panelElements().filter { $0.value(forKey: "accessibilityLabel") as? String == path }
            .compactMap { $0.value(forKey: "accessibilityValue") as? String }.first { !$0.isEmpty }
    }

    /// The tooltip of a button in the panel, which VoiceOver reads as its help.
    func tooltip(_ path: String) throws -> String? {
        try panelElements().filter { $0.value(forKey: "accessibilityLabel") as? String == path }
            .compactMap { $0.value(forKey: "accessibilityHelp") as? String }.first { !$0.isEmpty }
    }
}

extension WindowTests {
    @Test func iUseTheKeywordListWithoutTheMouse() async throws {
        let (model, _) = try await makeModel()
        model.expandsKeywordList = false
        let app = await HostedApp(model, size: NSSize(width: 1_200, height: 800))
        defer { app.close() }
        try await app.select("harbor.jpg")
        model.goToKeywordList()
        try #require(model.showsRightPanel && model.expandsKeywordList)
        await waitUntil { app.isInKeywordList }
        for letter in "rom" { try app.pressAnywhere(String(letter)) }
        #expect(model.paths == ["Italy", "Italy > Rome"])
        try await app.press(.down)
        try await app.press(.down)
        #expect(model.highlightedPath == "Italy > Rome")
        try await app.press(.returnKey)
        await model.newestChange?.value
        #expect(try model.savedKeywords(of: ["harbor.jpg"]) == [["Italy > Rome"]])
        await waitUntil { (try? app.keywordBox("Italy > Rome").state) == "checked" }
        // Holding it down doesn't take it away again.
        try app.pressAnywhere("\r", isRepeat: true)
        await model.newestChange?.value
        #expect(try model.savedKeywords(of: ["harbor.jpg"]) == [["Italy > Rome"]])

        try await app.press(.returnKey, .option)
        await model.waitForFilter()
        #expect(model.folderContents?.items.map(\.displayName).sorted() == ["beach.jpg", "harbor.jpg"])
        #expect(app.isInKeywordList)
        // Holding it down doesn't end the filter again.
        try app.pressAnywhere("\r", .option, isRepeat: true)
        #expect(model.filtering.chosen.keywordIDs == [try model.keywordID("Italy > Rome")])

        try await app.press(.escape)
        #expect(model.keywordList.text == "" && app.keywordListField?.stringValue == "")
        #expect(app.isInKeywordList)
        try await app.press(.down)
        try await app.press(.down)
        try await app.press(.right)
        #expect(model.paths == ["Family", "Italy", "Italy > Rome"])
        try await app.press(.left)
        #expect(model.paths == ["Family", "Italy"])
        try await app.press(.escape)
        #expect(app.window.firstResponder === (try app.grid()))
        #expect(model.keywordList.highlighted == nil, "no key is about it anymore")
    }

    @Test func theKeywordsMenuGoesToTheKeywordList() async throws {
        // A menu sends its actions through the app, which this creates.
        _ = NSApplication.shared
        let (model, _) = try await makeModel()
        let menu = NSHostingMenu(rootView: KeywordMenuItems(model: model))
        menu.update()
        let index = menu.indexOfItem(withTitle: "Go to Keyword List")
        try #require(index >= 0)
        menu.performActionForItem(at: index)
        #expect(model.showsRightPanel && model.keywordList.fieldRequest == 1)
    }

    /// Far down, where the field above the list isn't in view.
    @Test func goingToTheKeywordListAgainKeepsMyPlace() async throws {
        let names = (1...300).map { "K\(String(format: "%03d", $0))" }
        let (model, _) = try await makeModel(adding: names.joined(separator: ","))
        let app = await HostedApp(model, size: NSSize(width: 1_200, height: 800))
        defer { app.close() }
        try app.pressAnywhere("k", [.shift, .command])
        await waitUntil { app.isInKeywordList }
        try app.pressAnywhere("K")
        let id = try model.keywordID("K250")
        while model.keywordList.highlighted != id { try #require(model.moveInKeywordList(forward: true)) }
        await app.settle()
        let list = try app.panelList()
        let place = list.visibleRect
        try #require(place.minY > 1_000)

        try app.pressAnywhere("k", [.shift, .command])
        await app.settle()
        #expect(model.keywordList.renamedID == nil && app.keywordNameField == nil)
        #expect(model.keywordList.highlighted == id && app.isInKeywordList)
        #expect(model.keywordList.text == "K")
        // AppKit guesses how high a row is until it was in view, and corrects the place of the
        // list by a tiny part of a pixel once it knows. Nobody can see less than half of one.
        let moved = abs(list.visibleRect.minY - place.minY) * app.window.backingScaleFactor
        #expect(moved < 0.5, "\(place) \(list.visibleRect)")
        // The next letter goes on with the text.
        try app.pressAnywhere("2")
        #expect(model.keywordList.text == "K2")
    }

    @Test func voiceOverFindsWhatTheKeywordListOffers() async throws {
        let (model, _) = try await makeModel()
        model.showsRightPanel = true
        model.expandsKeywording = false
        let app = await HostedApp(model, size: NSSize(width: 1_200, height: 800))
        defer { app.close() }
        try #require(app.keywordListField != nil)
        try model.select(threePhotos)
        await waitUntil { (try? app.keywordBox("Family").label) == "Family, On all 3 photos and videos" }
        let onlyInside = "On none of 3 photos and videos, but 1 of them has a keyword inside it"
        #expect(try app.keywordBox("Italy").label == "Italy, \(onlyInside), closed")
        #expect(try app.keywordBox("Italy").help == "\(onlyInside). Add Italy (Return)")
        #expect(try app.keywordBox("Family").help == "Add Family, or remove it if all have it (Return)")
        try app.pressTriangle(of: "Italy")
        await waitUntil { (try? app.keywordBox("Italy > Rome").label) == "Italy > Rome, On 1 of 3 photos and videos" }
        // The tree shows the row at once, and SwiftUI updates the boxes a moment later.
        await waitUntil { (try? app.keywordBox("Italy").label) == "Italy, \(onlyInside), open" }
        // Narrowed, the list has nothing to open or close.
        model.keywordList.text = "ital"
        await waitUntil { (try? app.keywordBox("Italy").label) == "Italy, \(onlyInside)" }
        #expect(model.paths == ["Italy"])
        model.keywordList.text = ""
        await waitUntil { app.hasKeywordBox("Italy > Rome") }
        try app.keywordBox("Italy > Rome").press()
        await model.newestChange?.value
        await waitUntil { (try? app.keywordBox("Italy > Rome").state) == "checked" }
        #expect(try model.savedKeywords(of: threePhotos).allSatisfy { $0.contains("Italy > Rome") })
        try app.pressTriangle(of: "Italy")
        await waitUntil { !app.hasKeywordBox("Italy > Rome") }
        model.keywordList.text = "xyz"
        await app.settle()
        #expect(try app.panelTexts().contains("No keyword has this in its name."))
    }

    /// Both while the photo's keywords are read, and while a filter looks for the photos that
    /// fit after a change.
    @Test func aMarkCannotBeClickedBeforeItIsKnown() async throws {
        let (model, probe) = try await makeModel()
        model.showsRightPanel = true
        model.expandsKeywording = false
        let app = await HostedApp(model, size: NSSize(width: 1_200, height: 800))
        defer { app.close() }
        func isEnabled() throws -> Bool { try app.keywordBox("Family").isOn }
        try await app.select("beach.jpg")
        await waitUntil { (try? isEnabled()) == true }
        let gate = AppTestGate()
        defer { gate.open() }
        probe.blockNextRead(with: gate)
        try await app.select("sunset.jpg")
        // It looks as before for a moment.
        await waitUntil { (try? isEnabled()) == false }
        gate.open()
        await waitUntil { (try? isEnabled()) == true }

        // The photos of a refused change are being read again.
        model.refusedChanges.readCount = 1
        await app.settle()
        #expect(try !isEnabled())
        model.refusedChanges.readCount = 0
        await waitUntil { (try? isEnabled()) == true }
    }

    @Test func keywordsThatCannotBeReadAreNotCalledNone() async throws {
        let (model, probe) = try makeKeywordModel()
        model.expandsKeywordList = true
        model.showsRightPanel = true
        model.selectItem(nil)
        probe.setTreeFails(true)
        let app = await HostedApp(model, size: NSSize(width: 1_200, height: 800))
        defer { app.close() }
        try #require(app.keywordListField != nil)
        await waitUntil { (try? app.panelTexts().contains(KeywordText.notRead)) == true }
        #expect(try !app.panelTexts().contains(KeywordText.noneExist))
        probe.setTreeFails(false)
        try app.pressPanelButton("Try Again to Read All Keywords")
        await waitUntil { app.hasKeywordBox("Italy") }
        #expect(try !app.panelTexts().contains(KeywordText.notRead))
        // An empty catalog is something else.
        model.keywordTree = try KeywordTree([])
        await app.settle()
        #expect(try app.panelTexts().contains(KeywordText.noneExist))
    }

    /// 20 at the top, 9 inside each, and 10 inside each of these.
    @Test func thousandsOfKeywordsFitIntoTheSmallestWindow() async throws {
        let streets = (1...20).flatMap { place in
            (1...9).flatMap { town in (1...10).map { "Place \(place) > Town \(town) > Street \($0)" } }
        }
        let (model, probe) = try await makeModel(adding: streets.joined(separator: ","))
        for keyword in try #require(model.keywordTree).keywords { model.keywordList.setOpen(true, keyword.id) }
        try #require(model.keywordList.rows.count == 2_003)
        let app = await HostedApp(model, size: HostedApp.smallest)
        defer { app.close() }
        try app.splitView().setPosition(1_000, ofDividerAt: 0)
        await app.settle()
        model.goToKeywordList()
        await waitUntil { app.isInKeywordList }
        await app.settle()
        #expect(app.window.contentView?.frame.width == 960)
        #expect(app.model.gridRow.columns >= 2)
        #expect(try app.showsFullRow())
        #expect(try app.gridFrame().maxX <= 960 - 241)

        let list = try app.panelList()
        func madeRows() -> Int {
            var count = 0
            list.enumerateAvailableRowViews { _, _ in count += 1 }
            return count
        }
        // The heading and the field are above the rows and take the room of two or three.
        #expect((8...200).contains(madeRows()))
        // Far down, the highlighted keyword is in view, and the field still has the keyboard.
        for _ in 1...300 { _ = model.moveInKeywordList(forward: true) }
        await app.settle()
        #expect((10...200).contains(madeRows()))
        let place = try #require(model.highlightedPath)
        let frame = app.window.convertFromScreen(try app.keywordBox(place).frame)
        #expect(frame.minY >= 0 && frame.maxY <= app.window.contentLayoutRect.maxY)
        #expect(frame.minX >= 960 - 240 && frame.maxX <= 960)
        try app.pressAnywhere("s")
        #expect(model.keywordList.text == "s")
        await app.settle()
        let field = try #require(app.keywordListField)
        #expect(list.visibleRect.intersects(field.convert(field.bounds, to: list)), "I see what I type")
        #expect(probe.treeReads.count <= 2)
    }
}
#endif
