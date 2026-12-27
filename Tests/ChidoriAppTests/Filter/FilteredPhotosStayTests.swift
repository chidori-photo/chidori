// Scenarios: features/browsing/filtered-photos-stay.feature
#if DEBUG
import AppKit
import SwiftUI
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

private let unlabeled = MediaFilter(labels: [nil])

@MainActor
private extension ShuffledBrowser {
    /// Trip with its photos without a label, compared without a pause.
    func openUnlabeled() async -> [Int64] {
        comparison.wait = { _ in }
        await model.filter(labels: [nil])
        return shown
    }

    func setLabel(_ label: ChidoriDomain.Label?, of photo: Int64) async {
        model.selectItem(photo)
        await model.setSelectedItemLabel(label)
    }

    /// The same while the filter can't answer.
    func setLabelWithoutAnswer(_ label: ChidoriDomain.Label?, of photo: Int64) async throws {
        model.selectItem(photo)
        Task.immediate { await model.setSelectedItemLabel(label) }
        try await model.requireChangesToEnd()
    }

    func refresh() async {
        await model.refreshLibrary()
        await model.waitForFilter()
        await finishComparing()
    }

    /// How many photos no longer fit, and how many others do.
    var changes: [Int] { [comparison.changes?.leavingCount ?? 0, comparison.changes?.arrivingCount ?? 0] }
}

// MARK: - My changes

enum ChangeOfAPhoto: CaseIterable {
    case label, rating, keyword
}

@MainActor
@Test(arguments: FolderSortOrder.allCases, ChangeOfAPhoto.allCases)
func myChangeMovesNoPhotoInAFilteredFolder(order: FolderSortOrder, change: ChangeOfAPhoto) async throws {
    let browser = try await ShuffledBrowser(order: order, showsSubfolders: true)
    defer { browser.remove() }
    let model = browser.model
    browser.comparison.wait = { _ in }
    let rome = try browser.add("Rome", to: browser.shown)
    switch change {
    case .label: await model.filter(labels: [nil])
    case .rating: await model.filter(rating: .unrated)
    case .keyword: await model.filter(keywords: [rome])
    }
    let shown = browser.shown
    try #require(shown.count == 17)
    // For photos that I never saw, chidori asks first.
    model.loadItemsIfNeeded(ids: [shown[4], shown[5]])
    await waitUntil { [4, 5].allSatisfy { model.folderContents?.loadedItems[shown[$0]] != nil } }
    model.selection = MediaSelection([shown[4], shown[5]], activeID: shown[5])
    let selection = model.selection
    let revision = model.folderSnapshotRevision
    switch change {
    case .label: await model.setSelectedItemLabel(.red)
    case .rating: await model.rate(.rejected)
    case .keyword:
        model.changeSelectedKeyword(.remove(rome))
        await model.newestChange?.value
    }
    await browser.finishComparing()
    #expect(browser.shown == shown && model.selection == selection)
    #expect(model.folderSnapshotRevision == revision, "the views don't look again either")
    #expect(browser.changes == [2, 0] && model.canUpdatePhotos)

    await model.updatePhotos()
    let left = shown.filter { !selection.contains($0) }
    #expect(browser.shown == left)
    #expect(model.selection == MediaSelection(shown[6]), "the next one")
    #expect(!model.canUpdatePhotos && browser.comparison.fit == .allFit)
    #expect(model.spokenText?.text == "Showing what fits now, 15 photos")
}

/// The filter never answers here, so whatever waits for it would never be done.
@MainActor
@Test(arguments: ChangeOfAPhoto.allCases, [false, true])
func theNextChangeNeedsNoAnswerOfTheFilter(change: ChangeOfAPhoto, goesOn: Bool) async throws {
    let browser = try await ShuffledBrowser(order: .filename)
    defer { browser.remove() }
    let model = browser.model
    browser.comparison.wait = { _ in }
    let rome = try browser.add("Rome", to: browser.shown)
    await model.filter(keywords: [rome], labels: [nil], rating: .unrated)
    let shown = browser.shown
    try #require(shown.count == 12)
    let probe = try #require(model.probeFilter())
    let gate = AppTestGate()
    defer { gate.open() }
    probe.holdNextSearch(with: gate)
    await model.refreshLibrary()
    await waitUntil { probe.searches.count == 1 }

    model.selectItem(shown[0])
    for _ in 0..<3 {
        #expect(model.canChangePhotos && model.canLabelSelectedItem && model.enablesPhotoChanges)
        switch change {
        case .label: Task.immediate { await model.chooseSelectedItemLabel(.red, goesOn: goesOn) }
        case .rating: model.rateSelectedPhotos(.rejected, goesOn: goesOn)
        case .keyword:
            model.changeSelectedKeyword(.remove(rome))
            if goesOn { model.stepToPhoto(forward: true) }
        }
        if !goesOn { model.stepToPhoto(forward: true) }
    }
    try await model.requireChangesToEnd()
    await model.leaveTurns()
    #expect(probe.endedCount == 0 && probe.searches.count == 1, "nothing is searched beside that")
    #expect([model.labelError?.userMessage, model.ratingError?.userMessage, model.keywordError?.userMessage] == [nil, nil, nil])
    #expect(model.selection == MediaSelection(shown[3]) && browser.shown == shown)
    let changed = try shown.filter {
        let item = try browser.item($0)
        return try item.colorLabel == .red || item.rating == .rejected || model.savedKeywords(ofItem: $0).isEmpty
    }
    #expect(changed == Array(shown.prefix(3)))
}

@MainActor
@Test func aWrongLabelCanBeCorrectedOnThePhotoInView() async throws {
    let browser = try await ShuffledBrowser(order: .filename)
    defer { browser.remove() }
    let model = browser.model
    let shown = await browser.openUnlabeled()
    model.selectItem(shown[4])
    await model.setSelectedItemLabel(.red)
    await model.setSelectedItemLabel(.blue)
    #expect(model.selectedItemID == shown[4])
    #expect(try browser.item(shown[4]).colorLabel == .blue)
    await model.setSelectedItemLabel(nil)
    await browser.finishComparing()
    #expect(browser.shown == shown && browser.changes == [0, 0])
}

@MainActor
@Test(arguments: [false, true])
func afterUpdateTheNextPhotoIsActive(isLoupe: Bool) async throws {
    let browser = try await ShuffledBrowser(order: .filename)
    defer { browser.remove() }
    let model = browser.model
    let shown = await browser.openUnlabeled()
    model.selection = MediaSelection([shown[2], shown[4], shown[7]], activeID: shown[4])
    if isLoupe { model.openLoupe() }
    await model.setSelectedItemLabel(.green)
    #expect(model.selectedItemID == shown[4] && (model.loupe != nil) == isLoupe)
    await browser.finishComparing()
    #expect(browser.changes == [isLoupe ? 1 : 3, 0], "in Loupe view only the one shown")
    await model.updatePhotos()
    #expect(model.selectedItemID == (isLoupe ? shown[7] : shown[5]))
    #expect(model.selection.count == (isLoupe ? 2 : 1))
    #expect((model.loupe != nil) == isLoupe)

    // Nothing is left that handles G and Esc.
    model.closeLoupe()
    model.selectAllItems(activating: nil)
    await model.setSelectedItemLabel(.green)
    if let question = model.labelToConfirm { await model.confirmLabel(question) }
    if isLoupe { model.openLoupe() }
    await browser.finishComparing()
    await model.updatePhotos()
    #expect(browser.shown.isEmpty && model.selection.isEmpty && model.loupe == nil)
}

@MainActor
@Test func undoAndRedoMoveNoPhotoEither() async throws {
    let browser = try await ShuffledBrowser(order: .filename)
    defer { browser.remove() }
    let model = browser.model
    let shown = await browser.openUnlabeled()
    await browser.setLabel(.red, of: shown[0])
    await browser.finishComparing()
    try #require(browser.changes == [1, 0])
    await model.takeBack(.undo).value
    await browser.finishComparing()
    #expect(browser.shown == shown && browser.changes == [0, 0] && !model.canUpdatePhotos)
    await model.takeBack(.redo).value
    await browser.finishComparing()
    #expect(browser.shown == shown && browser.changes == [1, 0])

    // Once it is gone, it only comes back with Update.
    await model.updatePhotos()
    let left = Array(shown.dropFirst())
    #expect(browser.shown == left)
    await model.takeBack(.undo).value
    await browser.finishComparing()
    #expect(browser.shown == left && browser.changes == [0, 1])
    #expect(model.undoReport?.isShown == true, "I read what was undone, because I don't see it")
    #expect(model.spokenText?.text == "1 new photo fits")
    await model.updatePhotos()
    #expect(browser.shown == shown)
}

/// What a refused change needs stays (features/labeling/label-with-one-key.feature).
@MainActor
@Test func onlyARefusedChangeLocksTheNextOne() async throws {
    let browser = try await ShuffledBrowser(order: .filename)
    defer { browser.remove() }
    let model = browser.model
    let shown = await browser.openUnlabeled()
    let gate = AppTestGate()
    defer { gate.open() }
    let running = model.afterEarlierChanges { _ in await gate.wait() }
    #expect(model.canChangePhotos)
    model.selectItem(shown[0])
    model.refusedReadCount += 1
    #expect(!model.canChangePhotos && !model.enablesPhotoChanges && !model.canLabelSelectedItem)
    model.refusedReadCount -= 1
    gate.open()
    await running.value
}

// MARK: - What I see of photos that no longer fit

@MainActor
@Test func aPhotoThatNoLongerFitsCountsAsLongAsISeeIt() async throws {
    let browser = try await ShuffledBrowser(order: .filename)
    defer { browser.remove() }
    let model = browser.model
    try await browser.label([10, 11])
    let shown = await browser.openUnlabeled()
    try #require(shown.count == 10)
    await browser.setLabel(.red, of: shown[0])
    await browser.finishComparing()
    let contents = try #require(model.openContents)
    #expect(LibrarySummaryText.itemsText(contents) == "10 of 12 items")
    model.selectAllItems(activating: nil)
    #expect(model.selection.itemIDs == Set(shown))
    await model.setSelectedItemLabel(.blue)
    #expect(try shown.allSatisfy { try browser.item($0).colorLabel == .blue })
    #expect(model.stepToPhotoResult(from: shown[1], forward: false) == shown[0])
    await browser.finishComparing()
    #expect(browser.changes == [10, 0])
}

private extension AppModel {
    func stepToPhotoResult(from photo: Int64, forward: Bool) -> Int64? {
        selectItem(photo)
        stepToPhoto(forward: forward)
        return selectedItemID
    }
}

/// VoiceOver says it once, and not again with each refresh while photos are being indexed.
@MainActor
@Test func refreshesNeitherRepeatNorForgetWhatNoLongerFits() async throws {
    let browser = try await ShuffledBrowser(order: .filename, showsSubfolders: true)
    defer { browser.remove() }
    let model = browser.model
    let shown = await browser.openUnlabeled()
    await browser.setLabel(.red, of: shown[3])
    await browser.finishComparing()
    #expect(model.spokenText?.text == "1 photo no longer fits")
    let spoken = model.spokenText?.number
    var wasOff = false
    model.filtering.whilePlacing = { wasOff = wasOff || !model.canUpdatePhotos }
    for number in 1...3 {
        try browser.save(Int64(number), as: "z\(number).jpg", in: browser.trip)
        await browser.refresh()
        #expect(model.canUpdatePhotos && browser.changes == [1, 0])
    }
    #expect(!wasOff)
    #expect(browser.shown.count == shown.count + 3 && browser.shown.contains(shown[3]))
    #expect(model.spokenText?.number == spoken)
}

// MARK: - What else changes photos

@MainActor
@Test func aRefreshBringsNewPhotosThatFitAndNothingElse() async throws {
    let browser = try await ShuffledBrowser(order: .filename)
    defer { browser.remove() }
    let model = browser.model
    let all = browser.shown
    try await browser.label([6, 7])
    var shown = await browser.openUnlabeled()
    await browser.setLabel(.blue, of: all[1])
    // A check finds out that a hidden photo has no label, and one in view has another.
    try browser.label(nil, [all[6]])
    try browser.label(.green, [all[2]])
    try browser.save(1, as: "a1.jpg", in: browser.trip)
    try browser.save(2, as: "a2.jpg", in: browser.trip)
    let new = try browser.ids(in: browser.trip).filter { !all.contains($0) }
    try browser.label(.red, [new[1]])
    try browser.move(all[5], to: browser.day)
    await browser.refresh()
    shown.removeAll { $0 == all[5] }
    #expect(browser.shown == [new[0]] + shown)
    #expect(model.openContents?.allItems.count == 13)
    #expect(browser.changes == [2, 1])
    await model.updatePhotos()
    #expect(browser.shown == (try browser.ids(in: browser.trip)).filter { ![all[1], all[2], all[7], new[1]].contains($0) })
}

/// The photo that I look at is only somewhere else now, and stays in view although it no longer fits.
@MainActor
@Test func aRecognizedPhotoTakesThePlaceOfTheOneInView() async throws {
    let browser = try await ShuffledBrowser(order: .filename)
    defer { browser.remove() }
    let model = browser.model
    let all = browser.shown
    try await browser.label([8])
    _ = await browser.openUnlabeled()
    model.selectItem(all[2])
    try browser.move(all[2], to: browser.day)
    model.selectionReplacements = [all[2]: all[8]]
    await browser.refresh()
    #expect(browser.shown == all.filter { $0 != all[2] })
    #expect(model.selection == MediaSelection(all[8]))
    #expect(browser.changes == [1, 0])
}

@MainActor
@Test func aMovedOrRenamedKeywordMovesNoPhoto() async throws {
    let browser = try await ShuffledBrowser(order: .filename)
    defer { browser.remove() }
    let model = browser.model
    let all = browser.shown
    browser.comparison.wait = { _ in }
    let forum = try browser.add("Forum", to: [all[3], all[6]])
    let rome = try browser.add("Rome", to: [all[1]])
    await model.readKeywordTree()
    await model.filter(keywords: [rome])
    #expect(browser.shown == [all[1]])
    _ = try await model.changePhotos(using: browser.environment) { try $0.renameKeyword(rome, to: "Roma") }
    await model.filterAfterChange(.keywords)
    await browser.finishComparing()
    #expect(browser.changes == [0, 0])
    #expect(FilterText.summary(model.namedFilter, in: model.filtering.keywords, labels: .colors) == "Roma")

    _ = try await model.changePhotos(using: browser.environment) { try $0.moveKeyword(forum, into: rome) }
    await model.filterAfterChange(.keywords)
    await browser.finishComparing()
    #expect(browser.shown == [all[1]] && browser.changes == [0, 2])
    await model.updatePhotos()
    #expect(browser.shown == [all[1], all[3], all[6]])
}

enum NewView: CaseIterable {
    case sortOrder, random, subfolders
}

/// I asked for other photos or another order, so I see what fits now, as in a smart collection.
@MainActor
@Test(arguments: NewView.allCases)
func anotherOrderShowsWhatFitsNow(view: NewView) async throws {
    let browser = try await ShuffledBrowser(order: view == .random ? .random : .filename)
    defer { browser.remove() }
    let model = browser.model
    let shown = await browser.openUnlabeled()
    await browser.setLabel(.red, of: shown[3])
    await browser.finishComparing()
    try #require(browser.changes == [1, 0])
    let probe = try #require(model.probeFilter())
    let gate = AppTestGate()
    defer { gate.open() }
    probe.holdNextSearch(with: gate)
    switch view {
    case .sortOrder: await model.setFolderSortOrder(.dateAdded)
    case .random: await model.reshuffleCurrentFolder()
    case .subfolders: await model.setShowsSubfolders(true)
    }
    await waitUntil { probe.searches.count == 1 }
    #expect(browser.changes == [1, 0], "nobody says that all fit before the filter has answered")
    gate.open()
    await model.waitForFilter()
    let all = try #require(model.openContents).allItems.itemIDs
    #expect(all.count == (view == .subfolders ? 17 : 12))
    #expect(browser.shown == all.filter { $0 != shown[3] })
    #expect(browser.comparison.fit == .allFit && !model.canUpdatePhotos)
}

@MainActor
@Test func anotherFilterShowsWhatFitsNow() async throws {
    let browser = try await ShuffledBrowser(order: .filename)
    defer { browser.remove() }
    let model = browser.model
    let all = browser.shown
    let shown = await browser.openUnlabeled()
    await browser.setLabel(.red, of: shown[3])
    #expect(browser.shown == shown)
    await model.filter(labels: [.red])
    #expect(browser.shown == [shown[3]])
    await model.filter(labels: [nil])
    #expect(browser.shown == shown.filter { $0 != shown[3] })
    await browser.setLabel(.red, of: shown[4])
    model.clearFilter()
    await model.waitForFilter()
    #expect(browser.shown == all)
    #expect(!model.canUpdatePhotos)
}

/// The label was still waiting when I chose the filter.
@MainActor
@Test(arguments: [false, true])
func aFilterKnowsWhatIChangedRightBefore(labelsMore: Bool) async throws {
    let browser = try await ShuffledBrowser(order: .filename)
    defer { browser.remove() }
    let model = browser.model
    let all = browser.shown
    browser.comparison.wait = { _ in }
    let gate = AppTestGate()
    defer { gate.open() }
    model.afterEarlierChanges { _ in await gate.wait() }
    model.selectItem(all[2])
    model.rateSelectedPhotos(.stars(.five))
    await model.filter(rating: .unrated)
    #expect(browser.shown == all)
    if labelsMore {
        model.selectItem(all[3])
        model.rateSelectedPhotos(.stars(.five))
    }
    gate.open()
    await model.newestChange?.value
    await model.waitForFilter()
    await browser.finishComparing()
    // What I rated after the filter stays, so only Update can bring the rest up to date.
    #expect(browser.shown == (labelsMore ? all : all.filter { $0 != all[2] }))
    #expect(browser.changes == (labelsMore ? [2, 0] : [0, 0]))
}

// MARK: - When it looks

/// A search in a very large view takes a second or more, so quick labeling mustn't start one each
/// time.
@MainActor
@Test func theFilterLooksOnceAfterSeveralLabels() async throws {
    let browser = try await ShuffledBrowser(order: .filename)
    defer { browser.remove() }
    let model = browser.model
    await model.filter(labels: [nil])
    let probe = try #require(model.probeFilter())
    let pause = AppTestGate()
    defer { pause.open() }
    browser.comparison.wait = { _ in await pause.wait() }
    let shown = browser.shown
    for photo in shown.prefix(4) { await browser.setLabel(.red, of: photo) }
    #expect(probe.searches.isEmpty && browser.comparison.fit == .notCompared)
    #expect(!model.canUpdatePhotos)
    pause.open()
    await browser.finishComparing()
    #expect(probe.searches.count == 1 && browser.changes == [4, 0])
}

@MainActor
@Test func aLabelWhileAnotherFilterIsOnItsWayIsComparedAfterwards() async throws {
    let browser = try await ShuffledBrowser(order: .filename)
    defer { browser.remove() }
    let model = browser.model
    let all = browser.shown
    browser.comparison.wait = { _ in }
    let probe = try #require(model.probeFilter())
    let gate = AppTestGate()
    defer { gate.open() }
    probe.holdNextSearch(with: gate)
    model.setFilter(unlabeled)
    await waitUntil { probe.searches.count == 1 }
    try await browser.setLabelWithoutAnswer(.red, of: all[3])
    gate.open()
    await model.waitForFilter()
    await browser.finishComparing()
    #expect(browser.shown == all && browser.changes == [1, 0])

    // Update is about the filter in view, which is about to go.
    let next = AppTestGate()
    defer { next.open() }
    probe.holdNextSearch(with: next)
    model.setFilter(MediaFilter(labels: [.blue]))
    #expect(!model.canUpdatePhotos)
    next.open()
    await model.waitForFilter()
}

@MainActor
@Test func aLabelDuringAnUpdateIsComparedAfterwards() async throws {
    let browser = try await ShuffledBrowser(order: .filename)
    defer { browser.remove() }
    let model = browser.model
    let shown = await browser.openUnlabeled()
    await browser.setLabel(.red, of: shown[0])
    await browser.finishComparing()
    let probe = try #require(model.probeFilter())
    let gate = AppTestGate()
    defer { gate.open() }
    probe.holdNextSearch(with: gate)
    var hasEnded = false
    let update = Task {
        await model.updatePhotos()
        hasEnded = true
    }
    await waitUntil { probe.searches.count == 1 || hasEnded }
    try #require(probe.searches.count == 1)
    #expect(!model.canUpdatePhotos, "it is working on it")
    try await browser.setLabelWithoutAnswer(.red, of: shown[4])
    gate.open()
    await update.value
    await browser.finishComparing()
    #expect(browser.shown == Array(shown.dropFirst()) && browser.changes == [1, 0])
}

/// The check finds another item for the photo that I selected, which begins no new search.
@MainActor
@Test func aPhotoThatILabelDuringAnUpdateStaysAlsoAfterACheck() async throws {
    let browser = try await ShuffledBrowser(order: .filename)
    defer { browser.remove() }
    let model = browser.model
    let shown = await browser.openUnlabeled()
    await browser.setLabel(.red, of: shown[0])
    await browser.finishComparing()
    let probe = try #require(model.probeFilter())
    let gate = AppTestGate()
    defer { gate.open() }
    probe.holdNextSearch(with: gate)
    let update = Task.immediate { await model.updatePhotos() }
    await waitUntil { probe.searches.count == 1 }
    try await browser.setLabelWithoutAnswer(.red, of: shown[4])
    model.selectItem(shown[6])
    try browser.move(shown[6], to: browser.other)
    model.selectionReplacements = [shown[6]: shown[8]]
    await model.refreshLibrary()
    gate.open()
    await update.value
    await model.waitForFilter()
    #expect(browser.shown == shown.filter { ![shown[0], shown[6]].contains($0) })
    #expect(browser.changes == [1, 0] && model.selection == MediaSelection(shown[8]))
}

/// A search after a refresh finds out the same.
@MainActor
@Test func aRefreshSavesTheComparison() async throws {
    let browser = try await ShuffledBrowser(order: .filename)
    defer { browser.remove() }
    let model = browser.model
    await model.filter(labels: [nil])
    let probe = try #require(model.probeFilter())
    let pause = AppTestGate()
    defer { pause.open() }
    browser.comparison.wait = { _ in await pause.wait() }
    await browser.setLabel(.red, of: browser.shown[3])
    #expect(browser.comparison.fit == .notCompared)
    await model.refreshLibrary()
    await model.waitForFilter()
    pause.open()
    await browser.finishComparing()
    await model.leaveTurns()
    #expect(browser.changes == [1, 0] && probe.searches.count == 1)
}

@MainActor
@Test func withoutTheWindowVoiceOverSaysNothingAboutIt() async throws {
    let browser = try await ShuffledBrowser(order: .filename)
    defer { browser.remove() }
    let model = browser.model
    let shown = await browser.openUnlabeled()
    model.windowDidClose()
    let spoken = model.spokenText?.number
    try browser.label(.red, [shown[2]])
    await browser.refresh()
    #expect(browser.changes == [1, 0] && browser.shown == shown)
    #expect(model.spokenText?.number == spoken)
}

@MainActor
@Test func whatFitsIsNotForAnotherFolder() async throws {
    let browser = try await ShuffledBrowser(order: .filename)
    defer { browser.remove() }
    let model = browser.model
    let shown = await browser.openUnlabeled()
    await browser.setLabel(.red, of: shown[3])
    await browser.finishComparing()
    let probe = try #require(model.probeFilter())
    let gate = AppTestGate()
    defer { gate.open() }
    probe.holdNextSearch(with: gate)
    try await browser.setLabelWithoutAnswer(.red, of: shown[4])
    await waitUntil { probe.searches.count == 1 || browser.comparison.isUpToDate }
    await model.selectFolder(browser.other.id)
    #expect(!model.canUpdatePhotos)
    gate.open()
    await browser.finishComparing()
    #expect(browser.shown.count == 6 && !model.canUpdatePhotos)
    await model.filter(labels: [nil])
    #expect(browser.shown.count == 6 && browser.comparison.fit == .allFit)
}

/// Not every way to another folder ends the comparison.
@MainActor
@Test func aComparisonOfAnotherFolderIsNeverTold() async throws {
    let browser = try await ShuffledBrowser(order: .filename)
    defer { browser.remove() }
    let model = browser.model
    let shown = await browser.openUnlabeled()
    let probe = try #require(model.probeFilter())
    let gate = AppTestGate()
    defer { gate.open() }
    probe.holdNextSearch(with: gate)
    try await browser.setLabelWithoutAnswer(.red, of: shown[3])
    await waitUntil { probe.searches.count == 1 || browser.comparison.isUpToDate }
    try #require(probe.searches.count == 1)
    model.setFolderContents(OpenFolderContents(
        folder: browser.other,
        snapshot: try MediaIDSnapshot(folderID: browser.other.id, itemIDs: try browser.ids(in: browser.other)),
        loadedItems: LoadedMediaItems()))
    let spoken = model.spokenText?.number
    gate.open()
    await browser.finishComparing()
    #expect(browser.changes == [0, 0] && model.spokenText?.number == spoken)
}

// MARK: - Failures

@MainActor
@Test func ifItCannotBeComparedIReadItOnceAndThePhotosStay() async throws {
    let browser = try await ShuffledBrowser(order: .filename)
    defer { browser.remove() }
    let model = browser.model
    let shown = await browser.openUnlabeled()
    let probe = try #require(model.probeFilter())
    probe.setFails(true)
    await browser.setLabel(.red, of: shown[0])
    await browser.finishComparing()
    #expect(browser.shown == shown && model.canLabelSelectedItem)
    #expect(model.filterFailureText == FilterText.notUpdated)
    #expect(browser.comparison.fit == .unknown)
    probe.setFails(false)
    model.tryFilterAgain()
    await model.waitForFilter()
    #expect(model.filterFailureText == nil)
    #expect(browser.shown == shown && browser.changes == [1, 0], "trying again moves nothing either")
    // Once more, before anybody knows what fits.
    await model.takeBack(.undo).value
    await browser.finishComparing()
    try #require(browser.comparison.fit == .allFit)
    probe.setFails(true)
    await browser.setLabel(.red, of: shown[0])
    await browser.finishComparing()
    #expect(model.filterFailureText == FilterText.notUpdated && browser.comparison.fit == .unknown)
    model.filtering.failed = nil
    await browser.setLabel(.red, of: shown[1])
    await browser.finishComparing()
    #expect(model.filterFailureText == nil, "I was told already")
    // Also if it was known before that some don't fit.
    probe.setFails(false)
    await browser.setLabel(.blue, of: shown[1])
    await browser.finishComparing()
    try #require(browser.changes == [2, 0])
    probe.setFails(true)
    await browser.setLabel(.red, of: shown[1])
    await browser.finishComparing()
    #expect(model.filterFailureText == FilterText.notUpdated, "it is news again")
    // Once it could be found out, the message goes.
    probe.setFails(false)
    await browser.setLabel(.blue, of: shown[1])
    await browser.finishComparing()
    #expect(model.filterFailureText == nil)
    probe.setFails(true)
    await browser.setLabel(.red, of: shown[1])
    await browser.finishComparing()
    #expect(model.filterFailureText == FilterText.notUpdated)
    model.filtering.failed = nil
    await browser.setLabel(.blue, of: shown[1])
    await browser.finishComparing()
    #expect(model.filterFailureText == nil && browser.changes == [2, 0])

    // Another filter that fails changes nothing, but I am told each time.
    await model.filter(labels: [.red])
    #expect(model.filterFailureText == FilterText.failed)
    #expect(browser.shown == shown)
    probe.setFails(false)
    model.tryFilterAgain()
    await model.waitForFilter()
    #expect(browser.shown == [shown[0]] && model.filterFailureText == nil)
}

@MainActor
@Test func anotherFilterThatFailsLeavesWhatIsKnown() async throws {
    let browser = try await ShuffledBrowser(order: .filename)
    defer { browser.remove() }
    let model = browser.model
    _ = await browser.openUnlabeled()
    try #require(model.probeFilter()).setFails(true)
    await model.filter(labels: [.red])
    #expect(model.filterFailureText == FilterText.failed && browser.comparison.fit == .allFit)
    // The message about what I asked for counts more than a comparison that fails too.
    await browser.setLabel(.blue, of: browser.shown[1])
    await browser.finishComparing()
    #expect(model.filterFailureText == FilterText.failed && browser.comparison.fit == .unknown)
}

@MainActor
@Test func anUpdateThatFailsCanBeTriedAgain() async throws {
    let browser = try await ShuffledBrowser(order: .filename)
    defer { browser.remove() }
    let model = browser.model
    let shown = await browser.openUnlabeled()
    await browser.setLabel(.red, of: shown[0])
    await browser.finishComparing()
    let probe = try #require(model.probeFilter())
    probe.setFails(true)
    await model.updatePhotos()
    #expect(browser.shown == shown && model.canUpdatePhotos)
    #expect(model.filterFailureText == FilterText.notUpdated)
    probe.setFails(false)
    // I wanted other photos, and don't have them yet.
    await browser.setLabel(.blue, of: shown[0])
    await browser.finishComparing()
    #expect(model.filterFailureText == FilterText.notUpdated)
    // A refresh takes nothing out of view meanwhile, so the message is still true.
    await model.refreshLibrary()
    await model.waitForFilter()
    #expect(browser.shown == shown && browser.changes == [1, 0])
    #expect(model.filterFailureText == FilterText.notUpdated)
    model.tryFilterAgain()
    await model.waitForFilter()
    #expect(browser.shown == Array(shown.dropFirst()), "that is what I wanted")
    #expect(model.filterFailureText == nil)
}

/// Then an update would show the same photos.
@MainActor
@Test(arguments: [false, true])
func theMessageAboutAnUpdateGoesOnceAllPhotosFit(byRefresh: Bool) async throws {
    let browser = try await ShuffledBrowser(order: .filename)
    defer { browser.remove() }
    let model = browser.model
    let shown = await browser.openUnlabeled()
    await browser.setLabel(.red, of: shown[0])
    await browser.finishComparing()
    let probe = try #require(model.probeFilter())
    probe.setFails(true)
    await model.updatePhotos()
    try #require(model.filterFailureText == FilterText.notUpdated)
    probe.setFails(false)
    if byRefresh {
        try browser.label(nil, [shown[0]])
        await browser.refresh()
    } else {
        await model.takeBack(.undo).value
        await browser.finishComparing()
    }
    #expect(model.filterFailureText == nil && browser.comparison.fit == .allFit)
}

private enum FailedSearch: CaseIterable {
    case comparison, update, anotherFilter
}

/// The same message as before is news too, because I asked for it.
@MainActor
@Test(arguments: FailedSearch.allCases, [false, true])
private func tryingAgainAlwaysTellsWhatCameOfIt(search: FailedSearch, failsAgain: Bool) async throws {
    let browser = try await ShuffledBrowser(order: .filename)
    defer { browser.remove() }
    let model = browser.model
    let shown = await browser.openUnlabeled()
    await browser.setLabel(.red, of: shown[0])
    await browser.finishComparing()
    let probe = try #require(model.probeFilter())
    probe.setFails(true)
    switch search {
    case .comparison:
        await browser.setLabel(.blue, of: shown[0])
        await browser.finishComparing()
    case .update: await model.updatePhotos()
    case .anotherFilter: await model.filter(labels: [.red])
    }
    let message = try #require(model.filterFailureText)
    let spoken = model.spokenText?.number
    probe.setFails(failsAgain)
    for _ in 1...2 {
        let count = model.filtering.failureCount
        model.tryFilterAgain()
        await model.waitForFilter()
        await browser.finishComparing()
        guard failsAgain else { break }
        #expect(model.filterFailureText == message && browser.shown == shown)
        #expect(model.filtering.failureCount == count + 1, "VoiceOver says it each time")
    }
    guard !failsAgain else { return }
    #expect(model.filterFailureText == nil)
    switch search {
    case .comparison:
        #expect(model.spokenText?.number != spoken && model.spokenText?.text == "1 photo no longer fits")
    case .update:
        #expect(model.spokenText?.text == "Showing what fits now, 11 photos")
        #expect(browser.shown == Array(shown.dropFirst()))
    case .anotherFilter: #expect(browser.shown == [shown[0]])
    }
}

@MainActor
@Test func tryingAgainSaysThatAllPhotosFit() async throws {
    let browser = try await ShuffledBrowser(order: .filename)
    defer { browser.remove() }
    let model = browser.model
    let shown = await browser.openUnlabeled()
    let probe = try #require(model.probeFilter())
    probe.setFails(true)
    await browser.setLabel(.red, of: shown[0])
    await browser.finishComparing()
    await model.takeBack(.undo).value
    await browser.finishComparing()
    probe.setFails(false)
    model.tryFilterAgain()
    await model.waitForFilter()
    #expect(model.filterFailureText == nil && browser.comparison.fit == .allFit)
    #expect(model.spokenText?.text == "All photos fit, and no others do.")
    // It is over then. A refresh isn't news.
    var spoken = model.spokenText?.number
    await browser.refresh()
    #expect(model.spokenText?.number == spoken)

    // And if I choose another filter meanwhile, only that is told.
    probe.setFails(true)
    await browser.setLabel(.red, of: shown[0])
    await browser.finishComparing()
    try #require(model.filterFailureText == FilterText.notUpdated)
    probe.setFails(false)
    spoken = model.spokenText?.number
    model.tryFilterAgain()
    await model.filter(labels: [.red])
    #expect(browser.shown == [shown[0]] && model.spokenText?.number == spoken)
}

/// I opened a smart collection while chidori was trying again. Nobody waits for the result anymore, so
/// what is compared there is said only if it is news.
@MainActor
@Test func tryingAgainIsOverOnceSomethingElseIsOpen() async throws {
    let browser = try await ShuffledBrowser(order: .filename)
    defer { browser.remove() }
    let model = browser.model
    let shown = await browser.openUnlabeled()
    let italy = try await browser.createItaly().id
    let probe = try #require(model.probeFilter())
    probe.setFails(true)
    await browser.setLabel(.red, of: shown[0])
    await browser.finishComparing()
    try #require(model.filterFailureText == FilterText.notUpdated)
    probe.setFails(false)
    let gate = AppTestGate()
    defer { gate.open() }
    probe.holdNextSearch(with: gate)
    let count = probe.searches.count
    model.tryFilterAgain()
    await waitUntil { probe.searches.count > count }
    await model.openCollection(italy)
    gate.open()
    try browser.requireOpen("Italy")
    await browser.finishComparing()
    let spoken = model.spokenText?.number
    model.collectionMayHaveChanged(byUser: true)
    await browser.finishComparing()
    #expect(browser.comparison.fit == .allFit && model.spokenText?.number == spoken)
}

/// Another order, or the photos of subfolders, are chosen already. So a refresh shows them as soon as
/// it can, all at once and not mixed with those from before.
@MainActor
@Test(arguments: NewView.allCases)
func theNextRefreshShowsTheOrderThatFailed(view: NewView) async throws {
    let browser = try await ShuffledBrowser(order: view == .random ? .random : .filename)
    defer { browser.remove() }
    let model = browser.model
    try browser.save(1, as: "a.jpg", in: browser.trip)
    await model.refreshLibrary()
    let shown = await browser.openUnlabeled()
    try #require(shown.count == 13)
    await browser.setLabel(.red, of: shown[3])
    await browser.finishComparing()
    let probe = try #require(model.probeFilter())
    probe.setFails(true)
    switch view {
    case .sortOrder: await model.setFolderSortOrder(.dateAdded)
    case .random: await model.reshuffleCurrentFolder()
    case .subfolders: await model.setShowsSubfolders(true)
    }
    await model.waitForFilter()
    #expect(browser.shown == shown && model.filterFailureText == FilterText.notUpdated)
    // Neither do the photos of subfolders come one by one with a comparison.
    probe.setFails(false)
    await browser.setLabel(.blue, of: shown[3])
    await browser.finishComparing()
    #expect(browser.shown == shown && model.filterFailureText == FilterText.notUpdated)
    await browser.refresh()
    let all = try #require(model.openContents).allItems.itemIDs
    #expect(all.count == (view == .subfolders ? 18 : 13))
    #expect(browser.shown == all.filter { $0 != shown[3] })
    #expect(model.filterFailureText == nil && browser.comparison.fit == .allFit)
}

/// The other filter failed together with the photos of subfolders, which fit too.
@MainActor
@Test func nobodySaysThatAllFitWhileOtherPhotosAreMissing() async throws {
    let browser = try await ShuffledBrowser(order: .filename)
    defer { browser.remove() }
    let model = browser.model
    let shown = await browser.openUnlabeled()
    let probe = try #require(model.probeFilter())
    let gate = AppTestGate()
    defer { gate.open() }
    probe.holdNextSearch(with: gate)
    model.setFilter(MediaFilter(labels: [.red]))
    await waitUntil { probe.searches.count == 1 }
    probe.setFails(true)
    await model.setShowsSubfolders(true)
    await model.waitForFilter()
    await browser.finishComparing()
    #expect(model.filterFailureText == FilterText.failed && browser.shown == shown)
    #expect(browser.comparison.fit == .unknown)
    probe.setFails(false)
    await browser.refresh()
    #expect(browser.shown.count == 17 && browser.comparison.fit == .allFit)
}

/// Without a filter, all photos can always be shown.
@MainActor
@Test func anotherOrderComesAlthoughTheFirstFilterFails() async throws {
    let browser = try await ShuffledBrowser(order: .filename)
    defer { browser.remove() }
    let model = browser.model
    try browser.save(1, as: "a.jpg", in: browser.trip)
    await model.refreshLibrary()
    let shown = browser.shown
    let probe = try #require(model.probeFilter())
    let gate = AppTestGate()
    defer { gate.open() }
    probe.holdNextSearch(with: gate)
    model.setFilter(unlabeled)
    await waitUntil { probe.searches.count == 1 }
    probe.setFails(true)
    await model.setFolderSortOrder(.dateAdded)
    await model.waitForFilter()
    #expect(model.filterFailureText == FilterText.failed)
    #expect(browser.shown == Array(shown.dropFirst()) + [shown[0]])
}

/// The search that would have brought it gave way to another filter, which failed.
@MainActor
@Test func aNewPhotoComesAlthoughTheFiltersISinceChoseFailed() async throws {
    let browser = try await ShuffledBrowser(order: .filename)
    defer { browser.remove() }
    let model = browser.model
    let shown = await browser.openUnlabeled()
    let probe = try #require(model.probeFilter())
    let gate = AppTestGate()
    defer { gate.open() }
    probe.holdNextSearch(with: gate)
    model.setFilter(MediaFilter(labels: [.red]))
    await waitUntil { probe.searches.count == 1 }
    try browser.save(1, as: "z.jpg", in: browser.trip)
    await model.refreshLibrary()
    probe.failNextSearch()
    await model.filter(labels: [.blue])
    #expect(browser.shown.count == shown.count + 1 && browser.shown.starts(with: shown))
    #expect(browser.comparison.fit == .allFit && model.filterFailureText == FilterText.failed)
}

/// Otherwise chidori would search without end while the catalog can't be read.
@MainActor
@Test func itIsSearchedOnlyOnceMoreIfThatFailsToo() async throws {
    let browser = try await ShuffledBrowser(order: .filename)
    defer { browser.remove() }
    let model = browser.model
    let shown = await browser.openUnlabeled()
    let probe = try #require(model.probeFilter())
    let gate = AppTestGate()
    defer { gate.open() }
    probe.holdNextSearch(with: gate)
    model.setFilter(MediaFilter(labels: [.red]))
    await waitUntil { probe.searches.count == 1 }
    try browser.save(1, as: "z.jpg", in: browser.trip)
    await model.refreshLibrary()
    probe.setFails(true)
    model.setFilter(MediaFilter(labels: [.blue]))
    await waitUntil { model.filtering.search == nil || probe.searches.count > 3 }
    probe.setFails(false)
    #expect(probe.searches.map(\.labels) == [[.red], [.blue], [nil]])
    #expect(browser.shown == shown && model.filterFailureText == FilterText.failed)

    await model.refreshLibrary()
    await model.waitForFilter()
    #expect(browser.shown.count == shown.count + 1 && browser.shown.starts(with: shown))
}

/// What I asked for failed, so nobody shows it later without being asked.
@MainActor
@Test func aChangeThatEndsAfterAFailedFilterMovesNothing() async throws {
    let browser = try await ShuffledBrowser(order: .filename)
    defer { browser.remove() }
    let model = browser.model
    let shown = await browser.openUnlabeled()
    let gate = AppTestGate()
    defer { gate.open() }
    model.afterEarlierChanges { _ in await gate.wait() }
    model.selectItem(shown[2])
    Task.immediate { await model.setSelectedItemLabel(.red) }
    let probe = try #require(model.probeFilter())
    probe.setFails(true)
    await model.filter(labels: [.blue])
    try #require(model.filterFailureText == FilterText.failed)
    probe.setFails(false)
    gate.open()
    try await model.requireChangesToEnd()
    await model.waitForFilter()
    await browser.finishComparing()
    #expect(browser.shown == shown && browser.changes == [1, 0])
}

/// Each refresh would begin the search anew, and none would end while photos are being indexed.
@MainActor
@Test func subfoldersAppearAlthoughNewPhotosKeepArriving() async throws {
    let browser = try await ShuffledBrowser(order: .filename)
    defer { browser.remove() }
    let model = browser.model
    _ = await browser.openUnlabeled()
    let probe = try #require(model.probeFilter())
    let gate = AppTestGate()
    defer { gate.open() }
    probe.holdNextSearch(with: gate)
    await model.setShowsSubfolders(true)
    await waitUntil { probe.searches.count == 1 }
    let spoken = model.spokenText?.number
    for number in 1...3 {
        try browser.save(Int64(number), as: "z\(number).jpg", in: browser.trip)
        await model.refreshLibrary()
        #expect(model.openContents?.allItems.count == 17 + number)
    }
    await model.leaveTurns()
    #expect(probe.searches.count == 1 && model.spokenText?.number == spoken)
    gate.open()
    await model.waitForFilter()
    #expect(browser.shown.count == 20)
}

// MARK: - A simple model

/// What a filtered folder shows, in a few lines: photos come and go only when I ask for it, or
/// because they are new or gone.
private struct SimpleView {
    typealias Step = (photo: Int64, before: ChidoriDomain.Label?, after: ChidoriDomain.Label?)

    var inFolder: Set<Int64>
    var labels: [Int64: ChidoriDomain.Label] = [:]
    var filter: Set<ChidoriDomain.Label?> = []
    var shown: Set<Int64>
    var undo: [Step] = []
    var redo: [Step] = []

    func fits(_ photo: Int64) -> Bool { filter.isEmpty || filter.contains(labels[photo]) }
    var fitting: Set<Int64> { inFolder.filter(fits) }
    var changes: [Int] {
        filter.isEmpty ? [0, 0] : [shown.subtracting(fitting).count, fitting.subtracting(shown).count]
    }
}

private struct FixedRandom: RandomNumberGenerator {
    var state: UInt64

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var value = state
        value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
        value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
        return value ^ (value >> 31)
    }
}

@MainActor
@Test(arguments: 1...10 as ClosedRange<UInt64>)
func inAnyOrderOfChangesTheViewIsThatOfASimpleModel(seed: UInt64) async throws {
    let browser = try await ShuffledBrowser(order: seed.isMultiple(of: 2) ? .random : .filename)
    defer { browser.remove() }
    let model = browser.model
    browser.comparison.wait = { _ in }
    var random = FixedRandom(state: seed)
    let labels: [ChidoriDomain.Label?] = [nil, .red, .blue]
    var simple = SimpleView(inFolder: Set(browser.shown), shown: Set(browser.shown))
    var annotated: Set<Int64> = []
    var log: [String] = []
    var expectedOffers = 0

    for number in 1...50 {
        let photo = browser.shown.randomElement(using: &random)
        let action = Int.random(in: 0..<20, using: &random)
        switch action {
        case 0..<7:
            guard let photo else { continue }
            let label = labels.randomElement(using: &random)!
            await browser.setLabel(label, of: photo)
            #expect(model.selectedItemID == photo)
            if simple.labels[photo] != label {
                simple.undo.append((photo, simple.labels[photo], label))
                simple.redo = []
                simple.labels[photo] = label
            }
            annotated.insert(photo)
            log.append("label \(photo)")
        case 7..<9:
            await model.takeBack(.undo).value
            if let step = simple.undo.popLast() {
                simple.labels[step.photo] = step.before
                simple.redo.append(step)
            }
            log.append("undo")
        case 9:
            await model.takeBack(.redo).value
            if let step = simple.redo.popLast() {
                simple.labels[step.photo] = step.after
                simple.undo.append(step)
            }
            log.append("redo")
        case 10..<13:
            #expect(model.canUpdatePhotos == (simple.changes != [0, 0]), "\(log)")
            await model.updatePhotos()
            simple.shown = simple.fitting
            log.append("update")
        case 13:
            // A check finds that something else changed a photo that I didn't label.
            guard let other = simple.inFolder.subtracting(annotated).sorted().randomElement(using: &random) else { continue }
            let label = labels.randomElement(using: &random)!
            try browser.label(label, [other])
            simple.labels[other] = label
            await browser.refresh()
            log.append("check \(other)")
        case 14..<16:
            try browser.save(Int64(number), as: "m\(number).jpg", in: browser.trip)
            let new = try #require(Set(try browser.ids(in: browser.trip)).subtracting(simple.inFolder).first)
            let label = labels.randomElement(using: &random)!
            if label != nil { try browser.label(label, [new]) }
            simple.labels[new] = label
            simple.inFolder.insert(new)
            if simple.fits(new) { simple.shown.insert(new) }
            await browser.refresh()
            log.append("new \(new)")
        case 16:
            guard let photo, simple.inFolder.count > 4 else { continue }
            try browser.move(photo, to: browser.day)
            simple.inFolder.remove(photo)
            simple.shown.remove(photo)
            await browser.refresh()
            log.append("gone \(photo)")
        case 17:
            await model.setFolderSortOrder(model.folderSortOrder == .random ? .dateAdded : .random)
            simple.shown = simple.fitting
            log.append("sort")
        default:
            simple.filter = Set(labels.filter { _ in Bool.random(using: &random) })
            if simple.filter != model.filtering.chosen.labels { simple.shown = simple.fitting }
            await model.filter(labels: simple.filter)
            log.append("filter")
        }
        await model.waitForFilter()
        await browser.finishComparing()
        let all = try #require(model.openContents).allItems.itemIDs
        try #require(Set(all) == simple.inFolder, "\(log)")
        try #require(browser.shown == all.filter(simple.shown.contains), "\(log)")
        try #require(simple.filter.isEmpty || browser.changes == simple.changes, "\(log)")
        try #require(model.canUpdatePhotos == (simple.changes != [0, 0]), "\(log)")
        try #require(model.selection.itemIDs.isSubset(of: simple.shown), "\(log)")
        if model.canUpdatePhotos { expectedOffers += 1 }
    }
    #expect(expectedOffers > 0, "something was offered")
}

// MARK: - In the window

extension WindowTests {
    /// The message may be gone for less than a moment in between.
    @Test func voiceOverSaysAgainThatTryingAgainFailed() async throws {
        let browser = try await ShuffledBrowser(order: .filename)
        defer { browser.remove() }
        let model = browser.model
        let shown = await browser.openUnlabeled()
        let announcements = RecordedAnnouncements()
        defer { announcements.stop() }
        let app = await HostedApp(model, size: NSSize(width: 1_200, height: 850))
        defer { app.close() }
        try #require(model.probeFilter()).setFails(true)
        await browser.setLabel(.red, of: shown[0])
        await browser.finishComparing()
        func saysSo() async -> Bool { await announcements.said(in: app).joined().contains(FilterText.notUpdated) }
        #expect(await saysSo())
        for _ in 1...2 {
            #expect(await !saysSo())
            let button = try #require(try app.element("AXButton", "Try Again to Filter the Photos"))
            _ = button.perform(Selector(("accessibilityPerformPress")))
            await model.waitForFilter()
            #expect(await saysSo())
        }
    }

    @Test(arguments: [false, true], [false, true])
    func updateIsBesideTheNumberOfPhotos(showsBar: Bool, isLoupe: Bool) async throws {
        let browser = try await ShuffledBrowser(order: .filename)
        defer { browser.remove() }
        let model = browser.model
        let app = await HostedApp(model, size: NSSize(width: 1_200, height: 850))
        defer { app.close() }
        model.filtering.showsBar = showsBar
        await app.settle()
        #expect((try app.buttons()["Update Photos"] != nil) == showsBar)
        let shown = await browser.openUnlabeled()
        model.selectItem(shown[2])
        if isLoupe { model.openLoupe() }
        await app.settle()
        func button() throws -> NSObject { try #require(try app.element("AXButton", "Update Photos")) }
        func value() throws -> String? { try button().value(forKey: "accessibilityValue") as? String }
        func isOn() throws -> Bool? { try button().value(forKey: "accessibilityEnabled") as? Bool }
        func menuIsGray() -> Bool { grayItems(NSHostingMenu(rootView: GridMenuItems(model: model)))["Update Photos"] != nil }
        #expect(try isOn() == false && menuIsGray())
        #expect(try value() == "All photos fit, and no others do.")
        let places = try app.buttons()
        let place = try #require(places["Update Photos"])
        #expect(place.maxX < (try #require(places["Clear Filter"])).minX)

        await model.setSelectedItemLabel(.red)
        await browser.finishComparing()
        await app.settle()
        #expect(try isOn() == true && !menuIsGray())
        #expect(try value() == "1 photo no longer fits")
        #expect(try app.texts().contains("12 of 12 photos"))
        #expect(try app.buttons()["Update Photos"] == place && app.buttons()["Clear Filter"] == places["Clear Filter"])
        let point = app.window.convertFromScreen(place)
        #expect(try app.tooltip(at: NSPoint(x: point.midX, y: point.midY)) == "Update Photos: 1 photo no longer fits")
        if isLoupe { #expect(model.selectedItemID == shown[2]) }

        _ = try button().perform(Selector(("accessibilityPerformPress")))
        await waitUntil { browser.shown.count == 11 }
        await app.settle()
        #expect(try isOn() == false)
        #expect(try app.texts().contains("11 of 12 photos"))
        #expect(model.selectedItemID == shown[3] && (model.loupe != nil) == isLoupe)
        #expect(try app.controls(["AXCheckBox"])["Show Photos in Subfolders"] != nil, "it stays where it is")
    }
}
#endif
