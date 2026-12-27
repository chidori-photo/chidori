// Scenarios: features/browsing/filter-bar.feature
import Foundation
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

@MainActor
extension ShuffledBrowser {
    /// Labels some photos of the view behind the window's back, and shows that.
    func label(_ positions: [Int], _ label: ChidoriDomain.Label = .red) async throws {
        let writer = try #require(store.base as? any CatalogWriter)
        let ids = positions.map { shown[$0] }
        _ = try writer.setMediaItemColorLabels(ids.map { try item($0) }, label: label)
        await model.refreshLibrary()
    }

    func add(_ keyword: String, to ids: [Int64]) throws -> Int64 {
        let choices = try KeywordPath.list(in: keyword).map { KeywordChoice.new($0, inside: nil) }
        let items = try ids.map { try item($0) }
        _ = try environment.photoKeywords.add(choices, to: items)
        let name = try #require(KeywordPath.list(in: keyword).first?.names.last)
        return try #require(environment.photoKeywords.all().keywords.first { $0.name == name }).id
    }
}

// MARK: - The order

@MainActor
@Test func aFilterKeepsTheRandomOrderAndClearingItBringsItBack() async throws {
    let browser = try await ShuffledBrowser(showsSubfolders: true)
    defer { browser.remove() }
    try await browser.label([1, 4, 9, 16])
    let all = browser.shown
    let probe = try #require(browser.model.probeFilter())
    await browser.model.filter(labels: [.red])
    #expect(browser.shown == [1, 4, 9, 16].map { all[$0] })
    #expect(browser.model.openContents?.allItems.itemIDs == all)
    browser.model.clearFilter()
    await browser.model.waitForFilter()
    #expect(browser.shown == all)
    #expect(probe.searches.count == 1, "clearing asks nothing")
}

@MainActor
@Test func anotherOrderIsForThePhotosFoundAndForAllOthers() async throws {
    let browser = try await ShuffledBrowser(order: .filename)
    defer { browser.remove() }
    let model = browser.model
    try await browser.label([1, 4, 9])
    let all = browser.shown
    await model.filter(labels: [.red])
    #expect(browser.shown == [1, 4, 9].map { all[$0] })
    await model.setFolderSortOrder(.random)
    await model.waitForFilter()
    let shuffled = try #require(model.openContents).allItems.itemIDs
    try #require(shuffled != all)
    #expect(Set(browser.shown) == Set([1, 4, 9].map { all[$0] }))
    #expect(browser.shown == shuffled.filter(browser.shown.contains))
    // A refresh takes the order from what is there, which must be all photos.
    await model.refreshLibrary()
    await model.waitForFilter()
    #expect(model.openContents?.allItems.itemIDs == shuffled)
    model.clearFilter()
    await model.waitForFilter()
    #expect(browser.shown == shuffled)
}

/// The search for the order before is given up.
@MainActor
@Test func aSearchInTheOrderBeforeIsNeverShown() async throws {
    let browser = try await ShuffledBrowser(order: .filename)
    defer { browser.remove() }
    let model = browser.model
    try await browser.label([1, 4, 9])
    let probe = try #require(model.probeFilter())
    let gate = AppTestGate()
    probe.holdNextSearch(with: gate)
    model.setFilter(MediaFilter(labels: [.red]))
    await waitUntil { probe.searches.count == 1 }
    await model.setFolderSortOrder(.random)
    await model.waitForFilter()
    let shown = browser.shown
    #expect(shown == model.openContents?.allItems.itemIDs.filter(shown.contains))
    let revision = model.folderSnapshotRevision
    gate.open()
    await waitUntil { probe.endedCount == probe.searches.count }
    #expect(browser.shown == shown)
    #expect(model.folderSnapshotRevision == revision)
}

/// While photos are being indexed, a refresh comes several times a second. The search in
/// the new order would never end if each of them restarted it.
@MainActor
@Test func aNewOrderAppearsAlthoughNewPhotosKeepArriving() async throws {
    let browser = try await ShuffledBrowser(order: .filename)
    defer { browser.remove() }
    let model = browser.model
    try await browser.label([1, 4, 9])
    let red = [1, 4, 9].map { browser.shown[$0] }
    await model.filter(labels: [.red])
    let probe = try #require(model.probeFilter())
    let gate = AppTestGate()
    defer { gate.open() }
    probe.holdNextSearch(with: gate)
    await model.setFolderSortOrder(.random)
    await waitUntil { probe.searches.count == 1 }
    let revision = model.folderSnapshotRevision
    for number in 1...3 {
        try browser.save(Int64(number), as: "z\(number).jpg", in: browser.trip)
        await model.refreshLibrary()
    }
    #expect(probe.searches.count == 1, "it goes on")
    #expect(model.folderSnapshotRevision == revision, "the grid waits for the new order")
    #expect(browser.shown == red)
    gate.open()
    await model.waitForFilter()
    #expect(probe.searches.count == 2, "once more for all of the new photos")
    let all = try #require(model.openContents).allItems.itemIDs
    #expect(all.count == 15)
    #expect(browser.shown == all.filter(red.contains))
}

// MARK: - The selection

@MainActor
@Test func hiddenPhotosAreNoLongerSelected() async throws {
    let browser = try await ShuffledBrowser(order: .filename)
    defer { browser.remove() }
    let model = browser.model
    try await browser.label([2, 5, 8])
    let all = browser.shown
    model.selection = MediaSelection(Set([1, 2, 3, 8].map { all[$0] }), activeID: all[8])
    await model.filter(labels: [.red])
    #expect(model.selection.itemIDs == [all[2], all[8]])
    #expect(model.selection.activeID == all[8], "it is still there")

    model.clearFilter()
    await model.waitForFilter()
    model.selection = MediaSelection(Set([1, 2, 8].map { all[$0] }), activeID: all[1])
    await model.filter(labels: [.red])
    #expect(model.selection.itemIDs == [all[2], all[8]])
    #expect(model.selection.activeID == all[2], "the next selected one")
}

@MainActor
@Test(arguments: [(3, 5), (5, 5), (0, 2), (11, 8)])
func withoutAnySelectedPhotoLeftTheNextOneIsActive(active: Int, expected: Int) async throws {
    let browser = try await ShuffledBrowser(order: .filename)
    defer { browser.remove() }
    try await browser.label([2, 5, 8])
    let all = browser.shown
    browser.model.selectItem(all[active])
    await browser.model.filter(labels: [.red])
    #expect(browser.model.selection == MediaSelection(all[expected]))
}

@MainActor
@Test func withoutASelectionAFilterSelectsNothing() async throws {
    let browser = try await ShuffledBrowser(order: .filename)
    defer { browser.remove() }
    try await browser.label([2, 5, 8])
    browser.model.selectItem(nil)
    await browser.model.filter(labels: [.red])
    #expect(browser.model.selection.isEmpty)
}

/// A photo that left the folder isn't hidden by the filter.
@MainActor
@Test func aPhotoThatLeftTheFolderHasNoSuccessor() async throws {
    let browser = try await ShuffledBrowser(order: .filename)
    defer { browser.remove() }
    let model = browser.model
    try await browser.label([2, 5, 8])
    let all = browser.shown
    model.selectItem(all[5])
    await model.filter(labels: [.red])
    try browser.move(all[5], to: browser.day)
    await model.refreshLibrary()
    await model.waitForFilter()
    #expect(browser.shown == [all[2], all[8]])
    #expect(model.selection.isEmpty)
}

@MainActor
@Test func aRecognizedPhotoStaysSelectedInTheFilter() async throws {
    let browser = try await ShuffledBrowser(order: .filename)
    defer { browser.remove() }
    let model = browser.model
    try await browser.label([2, 5])
    let all = browser.shown
    model.selectItem(all[2])
    await model.filter(labels: [.red])
    let probe = try #require(model.probeFilter())
    let gate = AppTestGate()
    defer { gate.open() }
    probe.holdNextSearch(with: gate)
    model.filterAgain()
    await waitUntil { probe.searches.count == 1 }
    // A check found the photo of the first item again as the other one.
    try browser.move(all[2], to: browser.day)
    model.selectionReplacements = [all[2]: all[5]]
    await model.refreshLibrary()
    await model.waitForFilter()
    #expect(model.selection == MediaSelection(all[5]))
    #expect(model.selectionReplacements.isEmpty)
}

/// Only the search from before the check is given up, not the one after it.
@MainActor
@Test func aRecognizedPhotoAppearsAlthoughNewPhotosKeepArriving() async throws {
    let browser = try await ShuffledBrowser(order: .filename)
    defer { browser.remove() }
    let model = browser.model
    try await browser.label([2, 5])
    let all = browser.shown
    model.selectItem(all[2])
    await model.filter(labels: [.red])
    let probe = try #require(model.probeFilter())
    let gate = AppTestGate()
    defer { gate.open() }
    probe.holdNextSearch(with: gate)
    try browser.move(all[2], to: browser.day)
    model.selectionReplacements = [all[2]: all[5]]
    for number in 1...3 {
        try browser.save(Int64(number), as: "z\(number).jpg", in: browser.trip)
        await model.refreshLibrary()
        await waitUntil { !probe.searches.isEmpty }
    }
    #expect(probe.searches.count == 1)
    gate.open()
    await model.waitForFilter()
    #expect(probe.searches.count == 2)
    #expect(model.selection == MediaSelection(all[5]))
}

/// What a search in one folder still had to do has nothing to do with the next one.
@MainActor
@Test func aSearchThatEndsWithItsFolderLeavesNothingBehind() async throws {
    let browser = try await ShuffledBrowser(order: .filename)
    defer { browser.remove() }
    let model = browser.model
    let probe = try #require(model.probeFilter())
    let gate = AppTestGate()
    defer { gate.open() }
    await model.filter(labels: [nil])
    probe.holdNextSearch(with: gate)
    model.selectionReplacements = [browser.shown[2]: browser.shown[8]]
    await model.setFolderSortOrder(.dateAdded)
    await waitUntil { probe.searches.count == 2 }
    await model.selectFolder(browser.other.id)
    await model.selectFolder(browser.trip.id)

    let all = browser.shown
    try await browser.label([5, 8])
    model.selectItem(all[2])
    model.browserScrollAnchors[.grid] = BrowserScrollAnchor(itemID: all[3], offsetX: 0, offsetY: 0)
    await model.filter(labels: [.red])
    #expect(model.selection == MediaSelection(all[5]))
    #expect(model.gridScrollRestore?.anchor.itemID == all[5])
}

@MainActor
@Test func whatISelectWhileThePhotosAppearStaysSelected() async throws {
    let browser = try await ShuffledBrowser(order: .filename)
    defer { browser.remove() }
    let model = browser.model
    try await browser.label([2, 5, 8])
    let all = browser.shown
    model.selectItem(all[2])
    model.filtering.whilePlacing = { [weak model] in
        model?.filtering.whilePlacing = nil
        model?.selectItem(all[8])
    }
    await model.filter(labels: [.red])
    #expect(model.filtering.whilePlacing == nil)
    #expect(model.selection == MediaSelection(all[8]))
}

@MainActor
@Test(arguments: [false, true])
func theGridNeverJumpsBackWhileIScroll(scrolls: Bool) async throws {
    let browser = try await ShuffledBrowser(order: .filename)
    defer { browser.remove() }
    let model = browser.model
    try await browser.label([2, 5, 8])
    let all = browser.shown
    model.browserScrollAnchors[.grid] = BrowserScrollAnchor(itemID: all[3], offsetX: 0, offsetY: 0)
    let scrolled = BrowserScrollAnchor(itemID: all[8], offsetX: 0, offsetY: 40)
    if scrolls {
        model.filtering.whilePlacing = { [weak model] in model?.browserScrollAnchors[.grid] = scrolled }
    }
    await model.filter(labels: [.red])
    #expect(model.browserScrollAnchors[.grid]?.itemID == all[scrolls ? 8 : 5])
    #expect((model.gridScrollRestore == nil) == scrolls)
}

/// The views go to the active photo by themselves then, and not to a noted place.
@MainActor
@Test func anotherOrderCountsMoreThanAnotherFilter() async throws {
    let browser = try await ShuffledBrowser(order: .filename)
    defer { browser.remove() }
    let model = browser.model
    try await browser.label([2, 5, 8])
    model.browserScrollAnchors[.grid] = BrowserScrollAnchor(itemID: browser.shown[3], offsetX: 0, offsetY: 0)
    let probe = try #require(model.probeFilter())
    let gate = AppTestGate()
    defer { gate.open() }
    probe.holdNextSearch(with: gate)
    model.setFilter(MediaFilter(labels: [.red]))
    await waitUntil { probe.searches.count == 1 }
    let changes = model.placeChanges.count
    await model.setFolderSortOrder(.dateAdded)
    gate.open()
    await model.waitForFilter()
    #expect(browser.shown.count == 3)
    #expect(model.placeChanges.photosCause(since: changes) == .order)
    #expect(model.gridScrollRestore == nil)
}

@MainActor
@Test func theKeysAndSelectAllKnowOnlyThePhotosFound() async throws {
    let browser = try await ShuffledBrowser(order: .filename)
    defer { browser.remove() }
    let model = browser.model
    try await browser.label([2, 5, 8])
    let all = browser.shown
    await model.filter(labels: [.red])
    model.selectFirstItem()
    #expect(model.selectedItemID == all[2])
    model.stepToPhoto(forward: true)
    #expect(model.selectedItemID == all[5])
    model.selectLastItem()
    #expect(model.selectedItemID == all[8])
    model.stepToPhoto(forward: true)
    #expect(model.selectedItemID == all[8])
    model.selectAllItems(activating: nil)
    #expect(model.selection.itemIDs == Set([2, 5, 8].map { all[$0] }))
    // A label only goes to photos that I see.
    await model.setSelectedItemLabel(.blue)
    #expect(try all.filter { try browser.item($0).colorLabel == .blue } == [2, 5, 8].map { all[$0] })
}

// MARK: - Changes to labels and keywords

@MainActor
@Test(arguments: [false, true])
func labelingGoesOnWithTheNextPhoto(isLoupe: Bool) async throws {
    let browser = try await ShuffledBrowser(order: .filename)
    defer { browser.remove() }
    let model = browser.model
    try await browser.label([0, 1, 2, 3, 4, 6, 8, 9])
    let all = browser.shown
    // Left are 5, 7, 10 and 11.
    await model.filter(labels: [nil])
    model.selectItem(all[7])
    if isLoupe { model.openLoupe() }
    for next in [10, 11, 5] {
        await model.setSelectedItemLabel(.green)
        #expect(model.selection == MediaSelection(all[next]))
        #expect((model.loupe != nil) == isLoupe)
    }
    await model.setSelectedItemLabel(.green)
    #expect(browser.shown.isEmpty)
    #expect(model.selection.isEmpty)
    #expect(model.loupe == nil, "nothing would handle G and Esc")
    #expect(try [5, 7, 10, 11].allSatisfy { try browser.item(all[$0]).colorLabel == .green })
}

@MainActor
@Test func inLoupeViewLabelingStaysWithinTheSelectedPhotos() async throws {
    let browser = try await ShuffledBrowser(order: .filename)
    defer { browser.remove() }
    let model = browser.model
    let all = browser.shown
    await model.filter(labels: [nil])
    model.selection = MediaSelection([all[2], all[4], all[7]], activeID: all[4])
    model.openLoupe()
    await model.setSelectedItemLabel(.green)
    #expect(model.selection.activeID == all[7])
    #expect(model.selection.itemIDs == [all[2], all[7]])
}

/// Otherwise a second key would label a photo that is about to disappear, although I mean
/// the next one.
@MainActor
@Test func noPhotoIsLabeledWhileTheOneBeforeIsStillInView() async throws {
    let browser = try await ShuffledBrowser(order: .filename)
    defer { browser.remove() }
    let model = browser.model
    let all = browser.shown
    await model.filter(labels: [nil])
    model.selectItem(all[0])
    let probe = try #require(model.probeFilter())
    let gate = AppTestGate()
    defer { gate.open() }
    probe.holdNextSearch(with: gate)
    let first = Task { await model.setSelectedItemLabel(.red) }
    await waitUntil { probe.searches.count == 1 }
    #expect(!model.canLabelSelectedItem)
    await model.setSelectedItemLabel(.blue)
    gate.open()
    await first.value
    #expect(model.canLabelSelectedItem)
    #expect(model.selectedItemID == all[1])
    #expect(try browser.item(all[0]).colorLabel == .red)
}

/// A search that was already running may have asked before the label.
@MainActor
@Test func labelingStaysOffUntilASearchKnowsTheNewLabel() async throws {
    let browser = try await ShuffledBrowser(order: .filename)
    defer { browser.remove() }
    let model = browser.model
    let all = browser.shown
    await model.filter(labels: [nil])
    model.selectItem(all[0])
    let probe = try #require(model.probeFilter())
    let gates = [AppTestGate(), AppTestGate()]
    defer { gates.forEach { $0.open() } }
    probe.holdNextSearch(with: gates[0])
    await model.refreshLibrary()
    await waitUntil { probe.searches.count == 1 }
    probe.holdNextSearch(with: gates[1])
    let labeling = Task {
        await model.setSelectedItemLabel(.red)
        #expect(probe.endedCount == 2)
        #expect(!browser.shown.contains(all[0]))
    }
    await waitUntil { (try? browser.item(all[0]).colorLabel) == .red }
    gates[0].open()
    await waitUntil { probe.searches.count == 2 }
    await model.leaveTurns()
    #expect(!model.canLabelSelectedItem)
    gates[1].open()
    await labeling.value
    #expect(model.canLabelSelectedItem)
    #expect(model.selectedItemID == all[1])
}

@MainActor
@Test func afterARefusedLabelLabelingStaysOffUntilTheViewIsRight() async throws {
    let browser = try await ShuffledBrowser(order: .filename)
    defer { browser.remove() }
    let model = browser.model
    let all = browser.shown
    await model.filter(labels: [nil])
    model.selectItem(all[0])
    await waitUntil { model.folderContents?.loadedItems[all[0]] != nil }
    let probe = try #require(model.probeFilter())
    let gate = AppTestGate()
    defer { gate.open() }
    probe.holdNextSearch(with: gate)
    try browser.move(all[0], to: browser.day)
    let labeling = Task {
        await model.setSelectedItemLabel(.red)
        #expect(probe.endedCount > 0)
        #expect(!browser.shown.contains(all[0]))
    }
    await waitUntil { probe.searches.count == 1 }
    await model.leaveTurns()
    #expect(!model.canLabelSelectedItem)
    gate.open()
    await labeling.value
    #expect(model.labelError == .itemMoved)
    #expect(model.canLabelSelectedItem == !model.selection.isEmpty)
}

/// Whatever changes photos only has to do what this does.
@MainActor
@Test func labelingStaysOffAfterEveryChangeUntilTheFilterHasAnswered() async throws {
    let browser = try await ShuffledBrowser(order: .filename)
    defer { browser.remove() }
    let model = browser.model
    let all = browser.shown
    let rome = try browser.add("Rome", to: [all[3], all[6]])
    await model.filter(keywords: [rome])
    model.selectItem(all[3])
    let probe = try #require(model.probeFilter())
    let gates = [AppTestGate(), AppTestGate()]
    defer { gates.forEach { $0.open() } }
    probe.holdNextSearch(with: gates[0])
    let first = model.afterEarlierChanges { await $0.filterAfterChange(.keywords) }
    await waitUntil { probe.searches.count == 1 }
    #expect(!model.canLabelSelectedItem)
    let label = Task { await model.setSelectedItemLabel(.red) }
    // Another change comes before the answer to the first one.
    probe.holdNextSearch(with: gates[1])
    let second = model.afterEarlierChanges { await $0.filterAfterChange(.keywords) }
    gates[0].open()
    await first.value
    #expect(!model.canLabelSelectedItem)
    gates[1].open()
    await second.value
    await label.value
    #expect(try browser.item(all[3]).colorLabel == nil)
    #expect(model.canLabelSelectedItem)
}

/// Also if nothing in the window has the details of a photo that comes back.
@MainActor
@Test(arguments: [false, true])
func undoingALabelBringsThePhotoBack(isLoaded: Bool) async throws {
    let browser = try await ShuffledBrowser(order: .filename)
    defer { browser.remove() }
    let model = browser.model
    let all = browser.shown
    await model.filter(labels: [nil])
    model.selectItem(all[0])
    await model.setSelectedItemLabel(.red)
    #expect(browser.shown == Array(all.dropFirst()))
    await waitUntil { model.pendingItemLoads.isEmpty }
    if !isLoaded { model.folderContents?.loadedItems.remove(all[0]) }
    await model.takeBack(.undo).value
    #expect(browser.shown == all)
    #expect(model.selection == MediaSelection(all[1]))
    await model.takeBack(.redo).value
    #expect(browser.shown == Array(all.dropFirst()))
}

@MainActor
@Test func undoingAKeywordBringsThePhotoBack() async throws {
    let browser = try await ShuffledBrowser(order: .filename)
    defer { browser.remove() }
    let model = browser.model
    let all = browser.shown
    let rome = try browser.add("Rome", to: [all[3], all[6]])
    await model.filter(keywords: [rome])
    let photo = try browser.item(all[3])
    _ = try await model.changePhotos(using: browser.environment) { try $0.removeKeyword(rome, from: [photo]) }
    await model.filterAfterChange(.keywords)
    #expect(browser.shown == [all[6]])
    await model.takeBack(.undo).value
    #expect(browser.shown == [all[3], all[6]])
}

@MainActor
@Test func labelingStaysOffDuringAnUndoUntilTheFilterHasAnswered() async throws {
    let browser = try await ShuffledBrowser(order: .filename)
    defer { browser.remove() }
    let model = browser.model
    let all = browser.shown
    model.selectItem(all[0])
    await model.setSelectedItemLabel(.red)
    await model.filter(labels: [.red])
    try #require(model.selectedItemID == all[0])
    let probe = try #require(model.probeFilter())
    let gate = AppTestGate()
    defer { gate.open() }
    probe.holdNextSearch(with: gate)
    let undo = model.takeBack(.undo)
    #expect(!model.canLabelSelectedItem)
    await waitUntil { probe.searches.count == 1 }
    #expect(!model.canLabelSelectedItem)
    let label = Task { await model.setSelectedItemLabel(.blue) }
    await model.leaveTurns()
    gate.open()
    await undo.value
    await label.value
    #expect(browser.shown.isEmpty)
    #expect(try browser.item(all[0]).colorLabel == nil)
}

/// A search in a very large view takes a second or more.
@MainActor
@Test func aChangeThatTheFilterIgnoresNeedsNoSearch() async throws {
    let browser = try await ShuffledBrowser(order: .filename)
    defer { browser.remove() }
    let model = browser.model
    let all = browser.shown
    let rome = try browser.add("Rome", to: [all[3], all[6]])
    let probe = try #require(model.probeFilter())
    await model.filter(keywords: [rome])
    model.selectItem(all[3])
    await model.setSelectedItemLabel(.red)
    #expect(try browser.item(all[3]).colorLabel == .red)
    #expect(probe.searches.count == 1)
    await model.filter(labels: [.red])
    await model.filterAfterChange(.keywords)
    #expect(probe.searches.count == 2)
    #expect(browser.shown == [all[3]])
}

/// The filter that is on its way counts, and so does the one that is still shown, because
/// the window goes back to it if the search fails.
@MainActor
@Test(arguments: [false, true])
func aLabelCountsWhileAnotherFilterIsOnItsWay(fails: Bool) async throws {
    let browser = try await ShuffledBrowser(order: .filename)
    defer { browser.remove() }
    let model = browser.model
    let all = browser.shown
    let rome = try browser.add("Rome", to: [all[3], all[6]])
    if fails { await model.filter(labels: [nil]) }
    model.selectItem(all[3])
    let probe = try #require(model.probeFilter())
    let gate = AppTestGate()
    defer { gate.open() }
    probe.holdNextSearch(with: gate)
    probe.setFails(fails)
    model.setFilter(fails ? MediaFilter(keywordIDs: [rome]) : MediaFilter(labels: [nil]))
    await waitUntil { probe.searches.count == 1 }
    probe.setFails(false)
    let labeling = Task { await model.setSelectedItemLabel(.red) }
    await waitUntil { (try? browser.item(all[3]).colorLabel) == .red }
    gate.open()
    await labeling.value
    await model.waitForFilter()
    #expect(browser.shown == all.filter { $0 != all[3] })
}

@MainActor
@Test func aChangedKeywordHidesAPhotoAndBringsAnotherBack() async throws {
    let browser = try await ShuffledBrowser(order: .filename)
    defer { browser.remove() }
    let model = browser.model
    let all = browser.shown
    let rome = try browser.add("Italy > Rome", to: [all[3], all[6]])
    await model.loadFilterKeywords()
    #expect(FilterText.keyword(rome, in: model.filtering.keywords) == "Italy > Rome")
    await model.filter(keywords: [rome])
    #expect(browser.shown == [all[3], all[6]])
    _ = try browser.environment.photoKeywords.remove(rome, from: [browser.item(all[3])])
    let forum = try browser.add("Forum", to: [all[1]])
    let writer = browser.environment.photoKeywords
    _ = try writer.add([.new(KeywordPath(try KeywordName("Trevi")), inside: rome)], to: [browser.item(all[0])])
    await model.filterAfterChange(.keywords)
    #expect(browser.shown == [all[0], all[6]])
    #expect(FilterText.keyword(forum, in: model.filtering.keywords) == "Forum")
}

// MARK: - Folders, refreshes and errors

@MainActor
@Test func anotherFolderOpensWithoutTheFilter() async throws {
    let browser = try await ShuffledBrowser(order: .filename)
    defer { browser.remove() }
    let model = browser.model
    try await browser.label([2, 5])
    let all = browser.shown
    let probe = try #require(model.probeFilter())
    await model.filter(labels: [.red])
    await model.selectFolder(browser.other.id)
    #expect(browser.shown == (try browser.ids(in: browser.other)))
    #expect(model.filtering.chosen.isEmpty)
    #expect(!model.showsFilterRow)
    await model.selectFolder(browser.trip.id)
    #expect(browser.shown == all)
    #expect(probe.searches.count == 1)
}

@MainActor
@Test func theFilterStaysIfNoOtherFolderOpens() async throws {
    let browser = try await ShuffledBrowser(order: .filename)
    defer { browser.remove() }
    let model = browser.model
    try await browser.label([2, 5])
    let found = [2, 5].map { browser.shown[$0] }
    await model.filter(labels: [.red])
    await model.selectFolder(browser.trip.id)
    await model.waitForFilter()
    #expect(browser.shown == found, "opened again")
    await model.selectFolder(99_999)
    await model.waitForFilter()
    #expect(model.browserError == .folderNotFound)
    #expect(browser.shown == found)
    #expect(model.filtering.chosen == MediaFilter(labels: [.red]))
}

/// What the window goes back to can be from before the filter found its photos.
@MainActor
@Test func goingBackToTheFolderFindsItsPhotosAgain() async throws {
    let browser = try await ShuffledBrowser(order: .filename)
    defer { browser.remove() }
    let model = browser.model
    try await browser.label([2, 5])
    let before = try #require(model.folderContents)
    await model.filter(labels: [.red])
    let found = browser.shown
    model.setFolderContents(before)
    await model.waitForFilter()
    #expect(browser.shown == found && found.count == 2)
}

@MainActor
@Test func anAnswerForAnotherFolderIsNeverShown() async throws {
    let browser = try await ShuffledBrowser(order: .filename)
    defer { browser.remove() }
    let model = browser.model
    try await browser.label([2, 5])
    let probe = try #require(model.probeFilter())
    let gate = AppTestGate()
    probe.holdNextSearch(with: gate)
    model.setFilter(MediaFilter(labels: [.red]))
    await waitUntil { probe.searches.count == 1 }
    await model.selectFolder(browser.other.id)
    let contentsVersion = model.folderSnapshotRevision
    gate.open()
    await waitUntil { probe.endedCount == 1 }
    await model.selectFolder(browser.other.id)
    #expect(browser.shown == (try browser.ids(in: browser.other)))
    #expect(model.folderSnapshotRevision == contentsVersion + 1, "only opened again")
}

@MainActor
@Test func onlyTheFilterChosenLastIsShown() async throws {
    let browser = try await ShuffledBrowser(order: .filename)
    defer { browser.remove() }
    let model = browser.model
    try await browser.label([2, 5])
    try await browser.label([7], .blue)
    let all = browser.shown
    let probe = try #require(model.probeFilter())
    let gate = AppTestGate()
    probe.holdNextSearch(with: gate)
    model.setFilter(MediaFilter(labels: [.red]))
    await waitUntil { probe.searches.count == 1 }
    #expect(browser.shown == all && model.isLookingForPhotos, "until they are found")
    await model.filter(labels: [.blue])
    #expect(browser.shown == [all[7]])
    let revision = model.folderSnapshotRevision
    gate.open()
    await waitUntil { probe.endedCount == 2 }
    await model.filterAfterChange(.labels)
    #expect(browser.shown == [all[7]])
    #expect(model.folderSnapshotRevision == revision)
}

/// While photos are being indexed, new ones come several times a second.
@MainActor
@Test func newPhotosWaitForTheRunningSearch() async throws {
    let browser = try await ShuffledBrowser(order: .filename)
    defer { browser.remove() }
    let model = browser.model
    try await browser.label([2, 5])
    let all = browser.shown
    let probe = try #require(model.probeFilter())
    let gate = AppTestGate()
    defer { gate.open() }
    probe.holdNextSearch(with: gate)
    model.setFilter(MediaFilter(labels: [nil]))
    await waitUntil { probe.searches.count == 1 }
    for number in 1...3 {
        try browser.save(Int64(number), as: "z\(number).jpg", in: browser.trip)
        await model.refreshLibrary()
    }
    #expect(probe.searches.count == 1, "it goes on")
    #expect(model.openContents?.allItems.count == 15)
    gate.open()
    await model.waitForFilter()
    #expect(probe.searches.count == 2, "once more for all of them")
    #expect(browser.shown == (try browser.ids(in: browser.trip)).filter { ![all[2], all[5]].contains($0) })
    #expect(browser.shown.count == 13)
}

/// New photos came while chidori looked for the red ones.
@MainActor
@Test func givingUpAFilterBeforeItsAnswerShowsAllPhotosThereAreNow() async throws {
    let browser = try await ShuffledBrowser(order: .filename)
    defer { browser.remove() }
    let model = browser.model
    let probe = try #require(model.probeFilter())
    let gate = AppTestGate()
    defer { gate.open() }
    probe.holdNextSearch(with: gate)
    model.setFilter(MediaFilter(labels: [.red]))
    await waitUntil { probe.searches.count == 1 }
    try browser.save(1, as: "z1.jpg", in: browser.trip)
    await model.refreshLibrary()
    model.clearFilter()
    await model.waitForFilter()
    #expect(browser.shown == (try browser.ids(in: browser.trip)))
    #expect(browser.shown.count == 13)
    #expect(probe.searches.count == 1)
}

/// The same for a photo that comes while the window goes back to all of them.
@MainActor
@Test func aPhotoThatArrivesWhileTheFilterIsClearedStays() async throws {
    let browser = try await ShuffledBrowser(order: .filename)
    defer { browser.remove() }
    let model = browser.model
    let probe = try #require(model.probeFilter())
    let gate = AppTestGate()
    defer { gate.open() }
    probe.holdNextSearch(with: gate)
    model.setFilter(MediaFilter(labels: [.red]))
    await waitUntil { probe.searches.count == 1 }
    try browser.save(1, as: "z1.jpg", in: browser.trip)
    let refreshed = try browser.environment.getFolderContentsPage.execute(
        folderID: browser.trip.id, sortOrder: .filename)
    model.filtering.whilePlacing = { [weak model] in
        model?.filtering.whilePlacing = nil
        model?.showFolderContents(refreshed)
    }
    model.clearFilter()
    await model.waitForFilter()
    #expect(browser.shown == refreshed.snapshot.itemIDs)
    #expect(browser.shown.count == 13)
}

@MainActor
@Test func aFailedSearchChangesNothing() async throws {
    let browser = try await ShuffledBrowser(order: .filename)
    defer { browser.remove() }
    let model = browser.model
    try await browser.label([2, 5])
    let all = browser.shown
    let probe = try #require(model.probeFilter())
    probe.setFails(true)
    model.selectItem(all[0])
    await model.filter(labels: [.red])
    #expect(browser.shown == all)
    #expect(model.filtering.chosen.isEmpty)
    #expect(model.filtering.failed == MediaFilter(labels: [.red]))
    #expect(model.selectedItemID == all[0])
    probe.setFails(false)
    model.tryFilterAgain()
    await model.waitForFilter()
    #expect(browser.shown == [all[2], all[5]])
    #expect(model.filtering.failed == nil)
}

@MainActor
@Test func aMessageSaysThatPhotosMayNotFitAfterALabel() async throws {
    let browser = try await ShuffledBrowser(order: .filename)
    defer { browser.remove() }
    let model = browser.model
    let all = browser.shown
    await model.filter(labels: [nil])
    model.selectItem(all[0])
    let probe = try #require(model.probeFilter())
    probe.setFails(true)
    await model.setSelectedItemLabel(.red)
    #expect(browser.shown == all, "it couldn't disappear")
    #expect(model.canLabelSelectedItem)
    #expect(model.filterFailureText == FilterText.notUpdated)
    // Another filter that fails changes nothing.
    await model.filter(labels: [.red])
    #expect(model.filterFailureText == FilterText.failed)
    model.setFilter(MediaFilter(labels: [.blue]))
    await model.waitForFilter()

    await model.filterAfterChange(.labels)
    #expect(model.filterFailureText == FilterText.notUpdated)
    probe.setFails(false)
    // Whatever makes chidori look again also ends the message.
    await model.refreshLibrary()
    await model.waitForFilter()
    #expect(browser.shown == Array(all.dropFirst()))
    #expect(model.filterFailureText == nil)
}

#if DEBUG
@MainActor
@Test func aFilterSaysWhenFoldersAreNotIndexed() async throws {
    let indexed = PreviewFixtures.makeModel()
    indexed.toggleFilterLabel(.red)
    #expect(!indexed.filterMayLackPhotos)
    let partly = PreviewFixtures.makeModel(selection: .videos)
    #expect(!partly.filterMayLackPhotos, "only a filter can lack photos")
    partly.toggleFilterLabel(.red)
    #expect(partly.filterMayLackPhotos)
}
#endif

// MARK: - Texts and suggestions

private func tree() throws -> KeywordTree {
    func keyword(_ id: Int64, _ name: String, in parent: Int64? = nil) throws -> Keyword {
        Keyword(id: id, parentID: parent, name: try KeywordName(name))
    }
    return try KeywordTree([
        keyword(1, "Italy"), keyword(2, "Rome", in: 1), keyword(3, "Family"),
        keyword(4, "USA"), keyword(5, "Rome", in: 4),
    ])
}

@Test func suggestionsShowWhereAKeywordBelongs() throws {
    let tree = try tree()
    var search = KeywordSearch()
    #expect(search.suggestions(in: tree, without: []).isEmpty)
    search.typed = "rom"
    let found = search.suggestions(in: tree, without: [])
    #expect(found.map { FilterText.keyword($0, in: tree) } == ["Italy > Rome", "USA > Rome"])
    #expect(search.suggestions(in: tree, without: [2]) == [5], "it is chosen already")
    search.move(by: -1, in: found)
    #expect(search.index == 0)
    search.move(by: 1, in: found)
    search.move(by: 1, in: found)
    #expect(search.index == 1)
    search.typed = "r"
    #expect(search.index == 0, "other suggestions")
}

@Test func theSummarySaysWhatIsFiltered() throws {
    let tree = try tree()
    let filter = MediaFilter(keywordIDs: [3, 2, 9], labels: [.blue, nil, .red])
    #expect(FilterText.summary(filter, in: tree, labels: .colors) == "Deleted keyword, Family, Italy > Rome, No label or Red or Blue")
    #expect(FilterText.summary(MediaFilter(keywordIDs: [3]), in: tree, labels: .colors) == "Family")
    #expect(FilterText.summary(
        MediaFilter(keywordIDs: [3], labels: [.red], rating: .atLeast(.three)), in: tree, labels: .colors)
        == "Family, Red, 3 stars or more")
    #expect(FilterText.summary(MediaFilter(rating: .notRejected), in: tree, labels: .colors) == "Not rejected")
    #expect(FilterText.found(12, of: 3_500_000) == "12 of \(3_500_000.formatted()) photos")
}
