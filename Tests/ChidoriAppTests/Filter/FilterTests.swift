// Scenarios: features/browsing/filter-bar.feature
import Foundation
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

@MainActor
private extension ShuffledBrowser {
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
    let browser = try await ShuffledBrowser(settings: ShuffledBrowser.withSubfolders)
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
    await model.filterAfterChange()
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
    await model.filterAfterChange()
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
    #expect(FilterText.summary(filter, in: tree) == "Deleted keyword, Family, Italy > Rome, No label or Red or Blue")
    #expect(FilterText.summary(MediaFilter(keywordIDs: [3]), in: tree) == "Family")
    #expect(FilterText.found(12, of: 3_500_000) == "12 of \(3_500_000.formatted()) photos")
}
