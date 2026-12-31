// Scenarios: features/collections/open-a-smart-collection.feature
#if DEBUG
import AppKit
import SwiftUI
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

/// The real catalog, but a test can make a comparison fail or hold it up, and count them. One
/// that is held up has already read the catalog, so later changes aren't in its answer.
private final class ComparedCatalog: SmartCollectionCatalog, @unchecked Sendable {
    let gate = AppTestGate()
    private let base: any SmartCollectionCatalog
    private let lock = NSLock()
    private var searches = 0
    private var fails = false
    private var isHeld = false
    private var canceled: [Bool] = []

    init(_ base: any SmartCollectionCatalog) { self.base = base }

    var searchCount: Int { lock.withLock { searches } }
    /// Whether each one that is over by now was canceled.
    var wereCanceled: [Bool] { lock.withLock { canceled } }
    func setFails(_ fails: Bool) { lock.withLock { self.fails = fails } }
    func hold() { lock.withLock { isHeld = true } }

    func itemIDs(inSmartCollection id: Int64) async throws -> [Int64] {
        let (fails, isHeld) = lock.withLock {
            searches += 1
            return (self.fails, self.isHeld)
        }
        // Also if the search itself is canceled, which can be before it gets to the gate.
        defer { lock.withLock { canceled.append(Task.isCancelled) } }
        let found = try await base.itemIDs(inSmartCollection: id)
        if isHeld { await gate.wait() }
        try Task.checkCancellation()
        if fails { throw CatalogError.storageFailure }
        return found
    }

    func matchCount(of rules: RuleTree, editing id: Int64?) async throws -> RuleMatchCount {
        try await base.matchCount(of: rules, editing: id)
    }
    func collectionTree() throws -> CollectionTree { try base.collectionTree() }
    func smartCollections() throws -> [CollectionReference] { try base.smartCollections() }
    func collectionUses() throws -> CollectionUses { try base.collectionUses() }
    func smartCollection(id: Int64) throws -> SmartCollection { try base.smartCollection(id: id) }
}

/// Collects how long the app wanted to wait before each comparison. The waits go on when the
/// test says so.
private final class ComparisonWaits: @unchecked Sendable {
    private let lock = NSLock()
    private var pauses: [Duration] = []
    private var isOpen = false

    var all: [Duration] { lock.withLock { pauses } }
    func open() { lock.withLock { isOpen = true } }

    func wait(_ pause: Duration) async throws {
        lock.withLock { pauses.append(pause) }
        while !lock.withLock({ isOpen }) { try await Task.sleep(for: .milliseconds(1)) }
    }
}

@MainActor
private extension ShuffledBrowser {
    /// Italy with its four red photos, compared without a pause.
    func openItaly() async throws -> (id: Int64, shown: [Int64]) {
        comparison.wait = { _ in }
        let id = try await createItaly().id
        await model.openCollection(id)
        try requireOpen("Italy")
        return (id, shown)
    }

    func watchComparisons() throws -> ComparedCatalog {
        let database = try #require(store.base as? any SmartCollectionCatalog & CatalogWriter)
        let catalog = ComparedCatalog(database)
        model.environment?.smartCollections = SmartCollections(catalog: catalog, writer: database)
        return catalog
    }

    func setLabel(_ label: ChidoriDomain.Label?, of photo: Int64) async {
        model.selectItem(photo)
        await model.setSelectedItemLabel(label)
    }

    /// Comparisons wait until the test opens this.
    func holdBackComparisons() -> ComparisonWaits {
        let waits = ComparisonWaits()
        comparison.wait = { try await waits.wait($0) }
        return waits
    }
}

// MARK: - What Update would do

@MainActor
@Test func labelingTellsWhatUpdateWouldDo() async throws {
    let browser = try await ShuffledBrowser(order: .filename)
    defer { browser.remove() }
    let model = browser.model
    let shown = try await browser.openItaly().shown
    #expect(!model.canUpdatePhotos)

    await browser.setLabel(.blue, of: shown[1])
    await browser.finishComparing()
    #expect(model.canUpdatePhotos)
    #expect(browser.comparison.changes == FitChanges(leavingCount: 1, arrivingCount: 0))
    #expect(model.spokenText?.text == "1 photo no longer fits")
    let spoken = model.spokenText?.number
    #expect(browser.shown == shown)

    // The label itself is news, but not that there is one more.
    await browser.setLabel(nil, of: shown[2])
    await browser.finishComparing()
    #expect(browser.comparison.changes?.leavingCount == 2)
    #expect(model.spokenText?.text.contains("fit") == false && model.spokenText?.number == spoken.map { $0 + 1 })

    await model.takeBack(.undo).value
    await model.takeBack(.undo).value
    await browser.finishComparing()
    #expect(!model.canUpdatePhotos && browser.comparison.changes == nil)
    #expect(browser.shown == shown)
}

@MainActor
@Test func keywordsAndRulesOfAUsedCollectionCountToo() async throws {
    let browser = try await ShuffledBrowser(order: .filename)
    defer { browser.remove() }
    let model = browser.model
    browser.comparison.wait = { _ in }
    let red = try await browser.createItaly().id
    await model.openCollection(try await browser.create("Without keyword", .all([.collection(red), .noKeyword])))
    let shown = browser.shown
    try #require(shown.count == 4)
    model.selectItem(shown[0])
    await model.addKeywords("Rome")
    await browser.finishComparing()
    #expect(browser.comparison.changes?.leavingCount == 1)

    // As saving other rules does.
    try browser.writer.setRules(RuleTree(.any([.label(.red), .folder(browser.other.id, includesSubfolders: false)])), ofSmartCollection: red)
    await model.afterEarlierChanges { _ in }.value
    await browser.finishComparing()
    #expect(browser.comparison.changes?.arrivingCount == 5)
    #expect(browser.shown == shown)
}

/// A second keyword and undoing it change how many the photo has.
@MainActor
@Test func theNumberOfKeywordsIsCompared() async throws {
    let browser = try await ShuffledBrowser(order: .filename)
    defer { browser.remove() }
    let model = browser.model
    browser.comparison.wait = { _ in }
    let red = try await browser.createItaly().id
    let atMostOne = CollectionRule.numberOfKeywords(.atMost(try #require(NumberOfKeywords(1))))
    await model.openCollection(try await browser.create("Few", .all([.collection(red), atMostOne])))
    let shown = browser.shown
    try #require(shown.count == 4)
    model.selectItem(shown[0])
    // Two levels, but one keyword.
    await model.addKeywords("Places > Rome")
    await browser.finishComparing()
    #expect(!model.canUpdatePhotos)
    await model.addKeywords("Family")
    await browser.finishComparing()
    #expect(browser.comparison.changes == FitChanges(leavingCount: 1, arrivingCount: 0))
    #expect(browser.shown == shown)
    await model.takeBack(.undo).value
    await browser.finishComparing()
    #expect(!model.canUpdatePhotos)
}

@MainActor
@Test func whatACheckFindsIsCompared() async throws {
    let browser = try await ShuffledBrowser(order: .filename)
    defer { browser.remove() }
    let model = browser.model
    let shown = try await browser.openItaly().shown
    try browser.label(.red, try browser.ids(in: browser.trip).suffix(2))
    await model.loadLibrary(using: browser.environment, refreshing: .contents)
    await browser.finishComparing()
    #expect(browser.comparison.changes == FitChanges(leavingCount: 0, arrivingCount: 2))
    #expect(browser.shown == shown)
}

@MainActor
@Test func whatIndexingFindsIsCompared() async throws {
    let browser = try await ShuffledBrowser(order: .filename)
    defer { browser.remove() }
    let model = browser.model
    browser.comparison.wait = { _ in }
    await model.openCollection(try await browser.create("Photos", .kind(.photo)))
    let shown = browser.shown
    browser.addLateFolder(photos: 4)
    browser.lateGate.open()
    await model.indexEverything()
    await waitUntil { !model.isIndexing }
    await browser.finishComparing()
    #expect(browser.comparison.changes == FitChanges(leavingCount: 0, arrivingCount: 4))
    #expect(browser.shown == shown)
}

@Test(arguments: [
    (1, 0, "1 photo no longer fits"), (3, 0, "3 photos no longer fit"),
    (0, 1, "1 new photo fits"), (0, 12, "12 new photos fit"),
    (1, 1, "1 photo no longer fits, 1 new one does"), (3, 12, "3 photos no longer fit, 12 new ones do"),
])
func theTextSaysHowMany(leaving: Int, arriving: Int, text: String) {
    #expect(FitText.changes(FitChanges(leavingCount: leaving, arrivingCount: arriving)) == text)
}

@Test(arguments: [
    (PhotoFit.allFit, "All photos fit, and no others do."),
    (.differs(FitChanges(leavingCount: 3, arrivingCount: 0)), "3 photos no longer fit"),
    (.notCompared, "Finding out which photos fit."),
    (.unknown, "Couldn't find out which photos fit."),
])
func theButtonSaysWhatIsKnown(fit: PhotoFit, text: String) {
    #expect(FitText.state(fit) == text)
}

/// It is said by the button, but not by VoiceOver on its own.
@MainActor
@Test func untilTheyAreComparedNobodyKnowsWhetherAllFit() async throws {
    let browser = try await ShuffledBrowser(order: .filename)
    defer { browser.remove() }
    let model = browser.model
    let shown = try await browser.openItaly().shown
    #expect(browser.comparison.fit == .allFit)

    let waits = browser.holdBackComparisons()
    await browser.setLabel(.red, of: shown[1])
    let spoken = model.spokenText?.number
    #expect(browser.comparison.fit == .notCompared && !model.canUpdatePhotos)
    waits.open()
    await browser.finishComparing()
    #expect(browser.comparison.fit == .allFit)
    #expect(model.spokenText?.number == spoken)

    // The numbers from before stay until there are others.
    await browser.setLabel(.blue, of: shown[1])
    await browser.finishComparing()
    let changes = FitChanges(leavingCount: 1, arrivingCount: 0)
    #expect(browser.comparison.fit == .differs(changes))
    let more = browser.holdBackComparisons()
    await browser.setLabel(.blue, of: shown[2])
    #expect(browser.comparison.fit == .differs(changes) && model.canUpdatePhotos)
    more.open()
}

// MARK: - When it compares

/// The first answer says that all fit, but is too old by then.
@MainActor
@Test func aChangeDuringAComparisonIsComparedAfterwards() async throws {
    let browser = try await ShuffledBrowser(order: .filename)
    defer { browser.remove() }
    let shown = try await browser.openItaly().shown
    let catalog = try browser.watchComparisons()
    catalog.hold()
    await browser.setLabel(.red, of: shown[0])
    await waitUntil { catalog.searchCount == 1 || browser.comparison.isUpToDate }
    try #require(catalog.searchCount == 1)
    await browser.setLabel(.blue, of: shown[1])
    let waits = browser.holdBackComparisons()
    catalog.gate.open()
    await waitUntil { waits.all.count == 1 || browser.comparison.isUpToDate }
    #expect(browser.comparison.fit == .notCompared)
    waits.open()
    await browser.finishComparing()
    #expect(catalog.searchCount == 2)
    #expect(browser.comparison.changes?.leavingCount == 1)
}

/// Another order replaces the photos that are being compared, but is given up.
@MainActor
@Test func aComparisonThatIsCanceledIsMadeUpFor() async throws {
    let browser = try await ShuffledBrowser(order: .filename)
    defer { browser.remove() }
    let model = browser.model
    let shown = try await browser.openItaly().shown
    let catalog = try browser.watchComparisons()
    catalog.hold()
    await browser.setLabel(.blue, of: shown[1])
    await waitUntil { catalog.searchCount == 1 || browser.comparison.isUpToDate }
    try #require(catalog.searchCount == 1)
    let order = try await browser.startHeld { await $0.setFolderSortOrder(.dateAdded) }
    catalog.gate.open()
    await model.cancelOrder()
    await order.value
    browser.catalog.release()
    try #require(browser.shown == shown)
    await browser.finishComparing()
    #expect(catalog.searchCount == 2 && model.canUpdatePhotos)
}

/// Its photos were read after the label, so nothing is left to find out.
@MainActor
@Test func aLabelInAnotherCollectionStartsNoComparison() async throws {
    let browser = try await ShuffledBrowser(order: .filename)
    defer { browser.remove() }
    let model = browser.model
    let shown = try await browser.openItaly().shown
    let photos = try await browser.create("Photos", .kind(.photo))
    let waits = browser.holdBackComparisons()
    await browser.setLabel(.blue, of: shown[1])
    await waitUntil { waits.all.count == 1 }
    await model.openCollection(photos)
    try browser.requireOpen("Photos")
    await model.leaveTurns()
    #expect(waits.all.count == 1 && browser.comparison.isUpToDate)
    #expect(browser.comparison.fit == .allFit)
}

/// The rules are about the labels, and not about what these are called
/// (features/labeling/own-label-names.feature).
@MainActor
@Test func aNewNameOfALabelStartsNoComparison() async throws {
    let browser = try await ShuffledBrowser(order: .filename)
    defer { browser.remove() }
    let model = browser.model
    _ = try await browser.openItaly()
    let catalog = try browser.watchComparisons()
    let changeCount = browser.comparison.changeCount
    model.labelNaming.type("To print", for: .red)
    model.saveLabelName(.red)
    await model.newestChange?.value
    #expect(model.labelText.name(for: .red) == "To print")
    #expect(browser.comparison.changeCount == changeCount && browser.comparison.isUpToDate)
    #expect(catalog.searchCount == 0)
}

/// Those that open were read before the change.
@MainActor
@Test func aChangeWhileACollectionOpensIsComparedAfterwards() async throws {
    let browser = try await ShuffledBrowser(order: .filename)
    defer { browser.remove() }
    let model = browser.model
    let shown = try await browser.openItaly().shown
    let red = try await browser.create("Red", .label(.red))
    let opening = try await browser.startHeld { await $0.openCollection(red) }
    try browser.label(.blue, [shown[1]])
    await model.afterEarlierChanges { _ in }.value
    browser.catalog.release()
    await opening.value
    try browser.requireOpen("Red")
    try #require(browser.shown == shown)
    await browser.finishComparing()
    #expect(browser.comparison.changes?.leavingCount == 1)
}

/// - Parameter isGivenUp: The new order was complete, but I chose yet another one before it was
///   shown, and canceled that. So the first one is shown after all.
@MainActor
@Test(arguments: [false, true])
func anotherOrderForgetsTheNumbers(isGivenUp: Bool) async throws {
    let browser = try await ShuffledBrowser(order: .filename)
    defer { browser.remove() }
    let model = browser.model
    let shown = try await browser.openItaly().shown
    await browser.setLabel(.blue, of: shown[1])
    await browser.finishComparing()
    try #require(model.canUpdatePhotos)
    // No comparison corrects the numbers.
    let waits = browser.holdBackComparisons()
    if isGivenUp {
        let finish = try await browser.startUntilComplete { await $0.setFolderSortOrder(.captureDate) }
        let sorting = try await browser.startHeld { await $0.setFolderSortOrder(.dateAdded) }
        await finish()
        await model.cancelOrder()
        browser.catalog.release()
        await sorting.value
        try #require(model.folderSortOrder == .captureDate)
    } else {
        await model.reshuffleCurrentFolder()
        try #require(model.folderSortOrder == .random)
    }
    #expect(browser.shown.count == 3 && !browser.shown.contains(shown[1]))
    #expect(browser.comparison.fit == .allFit && !model.canUpdatePhotos)
    #expect(waits.all.isEmpty)
}

@MainActor
@Test func quickLabelingComparesOnceAfterAPause() async throws {
    let browser = try await ShuffledBrowser(order: .filename)
    defer { browser.remove() }
    let (id, shown) = try await browser.openItaly()
    let (catalog, waits) = (try browser.watchComparisons(), browser.holdBackComparisons())
    for (number, photo) in shown.prefix(3).enumerated() {
        await browser.setLabel(.blue, of: photo)
        // Each label starts the wait again.
        await waitUntil { waits.all.count == number + 1 || browser.comparison.isUpToDate }
        try #require(waits.all.count == number + 1)
    }
    #expect(waits.all.allSatisfy { $0 == .seconds(1) })
    // What indexing finds doesn't.
    browser.model.collectionMayHaveChanged(byUser: false)
    await browser.model.leaveTurns()
    #expect(waits.all.count == 3 && catalog.searchCount == 0)
    waits.open()
    await browser.finishComparing()
    #expect(browser.comparison.changes?.leavingCount == 3)
    #expect(catalog.searchCount == 1)
    #expect(browser.model.openContents?.source == .collection(id))
}

@Test func aLongComparisonIsFollowedByALongPause() {
    let start = ContinuousClock.now
    var pace = ComparisonPace()
    #expect(pace.pause(at: start) == .seconds(1))
    pace.note(from: start, to: start + .seconds(2))
    #expect(pace.pause(at: start + .seconds(2)) == .seconds(20))
    #expect(pace.pause(at: start + .seconds(7)) == .seconds(15))
    #expect(pace.pause(at: start + .seconds(60)) == .seconds(1))
}

/// Its answer would be about photos that aren't there anymore.
@MainActor
@Test(arguments: [false, true])
func aComparisonForPhotosThatAreGoneIsForgotten(opensFolder: Bool) async throws {
    let browser = try await ShuffledBrowser(order: .filename)
    defer { browser.remove() }
    let model = browser.model
    let (id, shown) = try await browser.openItaly()
    let catalog = try browser.watchComparisons()
    catalog.hold()
    await browser.setLabel(.blue, of: shown[1])
    await waitUntil { catalog.searchCount == 1 || browser.comparison.isUpToDate }
    try #require(catalog.searchCount == 1)
    if opensFolder {
        await model.selectFolder(browser.trip.id)
    } else {
        await model.selectFolder(browser.trip.id)
        await model.openCollection(id)
        #expect(browser.shown.count == 3)
    }
    catalog.gate.open()
    await model.leaveTurns()
    #expect(browser.comparison.changes == nil && !model.canUpdatePhotos)
    #expect(model.spokenText?.text.contains("fit") != true)
}

/// A label that I set while another order is worked out, or before I give that up.
@MainActor
@Test func aChangeBeforeAnotherOrderIsNotForgotten() async throws {
    let browser = try await ShuffledBrowser(order: .filename)
    defer { browser.remove() }
    let model = browser.model
    let shown = try await browser.openItaly().shown
    let waits = browser.holdBackComparisons()
    await browser.setLabel(.blue, of: shown[1])
    let order = try await browser.startHeld { await $0.setFolderSortOrder(.dateAdded) }
    waits.open()
    await model.cancelOrder()
    await order.value
    browser.catalog.release()
    #expect(browser.shown == shown)
    await browser.finishComparing()
    #expect(model.canUpdatePhotos)
}

// MARK: - Without the window

@MainActor
@Test func withoutTheWindowNoChangeIsCompared() async throws {
    let browser = try await ShuffledBrowser(order: .filename)
    defer { browser.remove() }
    let model = browser.model
    let shown = try await browser.openItaly().shown
    let (catalog, waits) = (try browser.watchComparisons(), browser.holdBackComparisons())
    waits.open()
    model.windowDidClose()
    await browser.setLabel(.blue, of: shown[1])
    await browser.setLabel(.blue, of: shown[2])
    await model.leaveTurns()
    #expect(waits.all.isEmpty && browser.comparison.fit == .notCompared)

    model.windowDidOpen()
    await browser.finishComparing()
    #expect(catalog.searchCount == 1 && browser.comparison.changes?.leavingCount == 2)

    // Nothing has changed since.
    model.windowDidClose()
    model.windowDidOpen()
    await model.leaveTurns()
    #expect(waits.all.count == 1 && browser.comparison.isUpToDate)
}

@MainActor
@Test func withoutTheWindowIndexingStartsNoComparison() async throws {
    let browser = try await ShuffledBrowser(order: .filename)
    defer { browser.remove() }
    let model = browser.model
    await model.openCollection(try await browser.create("Photos", .kind(.photo)))
    let (catalog, waits) = (try browser.watchComparisons(), browser.holdBackComparisons())
    waits.open()
    model.windowDidClose()
    browser.addLateFolder(photos: 4)
    browser.lateGate.open()
    await model.indexEverything()
    await waitUntil { !model.isIndexing }
    await model.leaveTurns()
    #expect(waits.all.isEmpty)

    model.windowDidOpen()
    await browser.finishComparing()
    #expect(catalog.searchCount == 1)
    #expect(browser.comparison.changes == FitChanges(leavingCount: 0, arrivingCount: 4))
}

/// - Parameter isRunning: Or else it still waits for a pause.
@MainActor
@Test(arguments: [false, true])
func closingTheWindowEndsAComparison(isRunning: Bool) async throws {
    let browser = try await ShuffledBrowser(order: .filename)
    defer { browser.remove() }
    let model = browser.model
    let shown = try await browser.openItaly().shown
    let (catalog, waits) = (try browser.watchComparisons(), browser.holdBackComparisons())
    if isRunning {
        waits.open()
        catalog.hold()
    }
    await browser.setLabel(.blue, of: shown[1])
    await waitUntil { isRunning ? catalog.searchCount == 1 : waits.all.count == 1 }
    model.windowDidClose()
    waits.open()
    catalog.gate.open()
    if isRunning {
        await waitUntil { !catalog.wereCanceled.isEmpty }
        #expect(catalog.wereCanceled == [true])
    } else {
        await model.leaveTurns()
        #expect(catalog.searchCount == 0)
    }

    model.windowDidOpen()
    await browser.finishComparing()
    #expect(browser.comparison.changes?.leavingCount == 1)
    #expect(catalog.searchCount == (isRunning ? 2 : 1))
}

// MARK: - Updating

@MainActor
@Test(arguments: [FolderSortOrder.filename, .random])
func anUpdateShowsWhatFitsNow(order: FolderSortOrder) async throws {
    let browser = try await ShuffledBrowser(order: order)
    defer { browser.remove() }
    let model = browser.model
    let (id, shown) = try await browser.openItaly()
    let new = Array(try browser.ids(in: browser.other).suffix(2))
    try browser.label(.red, new)
    await browser.setLabel(.blue, of: shown[1])
    model.selectItem(shown[2])
    model.toggleItem(shown[1])
    await browser.finishComparing()
    try #require(browser.comparison.changes == FitChanges(leavingCount: 1, arrivingCount: 2))

    await model.updatePhotos()
    let stayed = shown.filter { $0 != shown[1] }
    #expect(Set(browser.shown) == Set(stayed + new) && browser.shown.count == 5)
    #expect(browser.shown.filter { !new.contains($0) } == stayed)
    if order == .random { #expect(browser.shown.prefix(3) == stayed[...]) }
    #expect(model.selection.itemIDs == [shown[2]] && model.selectedItemID == shown[2])
    #expect(!model.canUpdatePhotos)
    #expect(model.spokenText?.text == "Showing what fits now, 5 photos")
    #expect(model.openContents?.source == .collection(id))

    // It can say so again.
    await browser.setLabel(.blue, of: shown[2])
    await browser.finishComparing()
    try #require(model.canUpdatePhotos)
    #expect(model.spokenText?.text == "1 photo no longer fits")
}

/// I took a label back right before the update, so no photo leaves or comes.
@MainActor
@Test func anUpdateThatFindsTheSamePhotosKnowsThatAllFit() async throws {
    let browser = try await ShuffledBrowser(order: .filename)
    defer { browser.remove() }
    let model = browser.model
    let shown = try await browser.openItaly().shown
    await browser.setLabel(.blue, of: shown[1])
    await browser.finishComparing()
    let waits = browser.holdBackComparisons()
    await browser.setLabel(.red, of: shown[1])
    await waitUntil { waits.all.count == 1 }
    try #require(model.canUpdatePhotos)
    await model.updatePhotos()
    await model.leaveTurns()
    #expect(browser.shown == shown && browser.comparison.fit == .allFit)
    #expect(waits.all.count == 1, "the update has read what is newest")
}

/// The last label is set while the photos are read.
@MainActor
@Test func aChangeDuringAnUpdateIsComparedAfterwards() async throws {
    let browser = try await ShuffledBrowser(order: .filename)
    defer { browser.remove() }
    let model = browser.model
    let shown = try await browser.openItaly().shown
    await browser.setLabel(.blue, of: shown[1])
    await browser.finishComparing()
    try #require(model.canUpdatePhotos)
    let update = try await browser.startHeld { await $0.updatePhotos() }
    #expect(!model.canUpdatePhotos, "one at a time")
    await browser.setLabel(.blue, of: shown[2])
    browser.catalog.release()
    await update.value
    #expect(browser.shown.count == 3)
    await browser.finishComparing()
    try #require(model.canUpdatePhotos)
    #expect(browser.comparison.changes?.leavingCount == 1)
}

@MainActor
@Test(arguments: [FolderSortOrder.filename, .random])
func aFolderThatOpensDuringAnUpdateCounts(order: FolderSortOrder) async throws {
    let browser = try await ShuffledBrowser(order: order)
    defer { browser.remove() }
    let model = browser.model
    let shown = try await browser.openItaly().shown
    await browser.setLabel(.blue, of: shown[1])
    await browser.finishComparing()
    try #require(model.canUpdatePhotos)
    let update = try await browser.startHeld(byComparing: order == .random) { await $0.updatePhotos() }
    let opening = Task { await model.selectFolder(browser.other.id) }
    await waitUntil { model.selectedSource == .folder(browser.other.id) }
    browser.catalog.release()
    await update.value
    await opening.value
    #expect(model.openName == "Other" && model.openContents != nil)
    #expect(try Set(browser.shown) == Set(browser.ids(in: browser.other)))
    #expect(model.collections.error == nil)
    #expect(model.spokenText?.text.contains("Updated") != true)
}

// MARK: - It can't be found

@MainActor
@Test func aDeletedKeywordIsToldOnce() async throws {
    let browser = try await ShuffledBrowser(order: .filename)
    defer { browser.remove() }
    let model = browser.model
    browser.comparison.wait = { _ in }
    var shown: [Int64] = []
    try await browser.deleteKeyword("Rome") { rome in
        await model.openCollection(try await browser.create("Not Rome", .not(.keyword(rome, includesNested: true))))
        shown = browser.shown
        try #require(!shown.isEmpty)
    }
    await model.afterEarlierChanges { _ in }.value
    await browser.finishComparing()
    let message = "The photos of “Not Rome” stay as they are, because its rules name a deleted keyword."
    #expect(model.collections.error?.userMessage == message)
    #expect(model.spokenText?.text == "Problem: \(message)")
    #expect(browser.shown == shown && !model.canUpdatePhotos)

    model.collections.error = nil
    let catalog = try browser.watchComparisons()
    await browser.setLabel(.blue, of: shown[1])
    await browser.finishComparing()
    #expect(catalog.searchCount == 1 && model.collections.error == nil)
    #expect(browser.comparison.fit == .unknown)
}

/// It is news again once it could be found out in between.
@MainActor
@Test func aFailureAfterASuccessIsToldAgain() async throws {
    let browser = try await ShuffledBrowser(order: .filename)
    defer { browser.remove() }
    let model = browser.model
    let shown = try await browser.openItaly().shown
    let catalog = try browser.watchComparisons()
    for round in 1...2 {
        catalog.setFails(true)
        await browser.setLabel(.red, of: shown[1])
        await browser.finishComparing()
        #expect(model.collections.error == .couldNotCompare(name: "Italy"), "round \(round)")
        #expect(browser.comparison.fit == .unknown)
        model.collections.error = nil
        catalog.setFails(false)
        await browser.setLabel(.red, of: shown[1])
        await browser.finishComparing()
        #expect(browser.comparison.fit == .allFit)
    }
}

@MainActor
@Test func aComparisonThatFailedCanBeTriedAgain() async throws {
    let browser = try await ShuffledBrowser(order: .filename)
    defer { browser.remove() }
    let model = browser.model
    let shown = try await browser.openItaly().shown
    let catalog = try browser.watchComparisons()
    catalog.setFails(true)
    await browser.setLabel(.blue, of: shown[1])
    await browser.finishComparing()
    #expect(model.collections.error?.userMessage == "Couldn't find out whether the photos of “Italy” still fit its rules.")
    catalog.setFails(false)
    model.compareCollectionAgain()
    #expect(model.collections.error == nil)
    await browser.finishComparing()
    #expect(model.canUpdatePhotos)
}

@MainActor
@Test func anUpdateThatFailsChangesNothingAndCanBeTriedAgain() async throws {
    let browser = try await ShuffledBrowser(order: .filename)
    defer { browser.remove() }
    let model = browser.model
    let shown = try await browser.openItaly().shown
    await browser.setLabel(.blue, of: shown[1])
    await browser.finishComparing()
    try #require(model.canUpdatePhotos)
    for _ in 0..<2 {
        browser.catalog.setOrderFailure(CatalogError.storageFailure)
        await model.updatePhotos()
        #expect(model.collections.error?.userMessage == "Couldn't update the smart collection “Italy”. Try again.")
        #expect(browser.shown == shown && model.canUpdatePhotos)
    }
    browser.catalog.setOrderFailure(nil)
    await model.updatePhotos()
    #expect(browser.shown.count == 3 && model.collections.error == nil)
}

/// Nothing has changed, so a comparison would only fail too.
@MainActor
@Test func anUpdateThatFailsIsToldOnce() async throws {
    let browser = try await ShuffledBrowser(order: .filename)
    defer { browser.remove() }
    let model = browser.model
    let shown = try await browser.openItaly().shown
    await browser.setLabel(.blue, of: shown[1])
    await browser.finishComparing()
    try #require(model.canUpdatePhotos)
    let spoken = try #require(model.spokenText?.number)
    let catalog = try browser.watchComparisons()
    catalog.setFails(true)
    browser.catalog.setOrderFailure(CatalogError.storageFailure)
    await model.updatePhotos()
    await browser.finishComparing()
    #expect(model.collections.error == .couldNotUpdate(name: "Italy"))
    #expect(model.spokenText?.number == spoken + 1)
    #expect(catalog.searchCount == 0)
}

/// Before the update, or while it reads.
@MainActor
@Test(arguments: [false, true])
func aChangeIsComparedAlsoIfTheUpdateFails(isDuring: Bool) async throws {
    let browser = try await ShuffledBrowser(order: .filename)
    defer { browser.remove() }
    let model = browser.model
    let shown = try await browser.openItaly().shown
    await browser.setLabel(.blue, of: shown[1])
    await browser.finishComparing()
    try #require(model.canUpdatePhotos)
    let waits = browser.holdBackComparisons()
    if !isDuring { await browser.setLabel(.blue, of: shown[2]) }
    let update = try await browser.startHeld { await $0.updatePhotos() }
    if isDuring { await browser.setLabel(.blue, of: shown[2]) }
    browser.catalog.setOrderFailure(CatalogError.storageFailure)
    browser.catalog.release()
    await update.value
    try #require(model.collections.error == .couldNotUpdate(name: "Italy"))
    waits.open()
    await browser.finishComparing()
    #expect(browser.comparison.changes?.leavingCount == 2)
}

// MARK: - In the window

extension WindowTests {
    @Test func updateIsInThePlaceOfTheSwitch() async throws {
        let browser = try await ShuffledBrowser(order: .filename)
        defer { browser.remove() }
        let model = browser.model
        let app = await HostedApp(model, size: NSSize(width: 1_200, height: 850))
        defer { app.close() }
        let switchPlace = try #require(try app.controls(["AXCheckBox"])["Show Photos in Subfolders"])
        let sortPlace = try #require(try app.menus()["Filename"])
        func menuIsGray() -> Bool { grayItems(NSHostingMenu(rootView: GridMenuItems(model: model)))["Update Photos"] != nil }
        #expect(menuIsGray())

        let shown = try await browser.openItaly().shown
        await app.settle()
        #expect(try app.controls(["AXCheckBox"])["Show Photos in Subfolders"] == nil)
        #expect(try app.buttons()["Update Photos"] == switchPlace)
        #expect(try app.menus()["Filename"] == sortPlace)
        func button() throws -> NSObject { try #require(try app.element("AXButton", "Update Photos")) }
        #expect(try button().value(forKey: "accessibilityEnabled") as? Bool == false)
        #expect(try button().value(forKey: "accessibilityValue") as? String == "All photos fit, and no others do.")
        #expect(menuIsGray())

        await browser.setLabel(.blue, of: shown[1])
        await browser.finishComparing()
        await app.settle()
        #expect(try button().value(forKey: "accessibilityEnabled") as? Bool == true)
        #expect(try button().value(forKey: "accessibilityValue") as? String == "1 photo no longer fits")
        #expect(!menuIsGray())
        let place = app.window.convertFromScreen(switchPlace)
        #expect(try app.tooltip(at: NSPoint(x: place.midX, y: place.midY)) == "Update Photos: 1 photo no longer fits")

        try await app.focusButton("Update Photos")
        _ = try button().perform(NSSelectorFromString("accessibilityPerformPress"))
        await waitUntil { browser.shown.count == 3 }
        await app.settle()
        #expect(try button().value(forKey: "accessibilityEnabled") as? Bool == false)
        app.expectKeyboard(in: try app.grid())

        await model.selectFolder(browser.trip.id)
        await app.settle()
        #expect(try app.buttons()["Update Photos"] == nil)
        #expect(try app.controls(["AXCheckBox"])["Show Photos in Subfolders"] == switchPlace)
    }

    /// The photos in view stay, although others come before them.
    @Test(arguments: PreferredScrollBars.all, [1, 2] as [CGFloat])
    func anUpdateMovesNoPhotoInView(scrollBars: NSScroller.Style, pixelsPerPoint: CGFloat) async throws {
        let browser = try await ShuffledBrowser(order: .filename)
        defer { browser.remove() }
        let model = browser.model
        browser.comparison.wait = { _ in }
        for number in 0..<60 {
            try browser.save(1_000 + Int64(number), as: String(format: "a%02d.jpg", number), in: browser.trip, hasFile: true)
        }
        let all = try browser.ids(in: browser.trip)
        try browser.label(.red, Array(all.dropFirst(6)))
        await model.openCollection(try await browser.create("Red", .label(.red)))
        let app = await HostedApp(
            model, size: NSSize(width: 900, height: 600), scrollBars: scrollBars, pixelsPerPoint: pixelsPerPoint)
        defer { app.close() }
        try await app.scrollGrid(by: 500)
        let first = try app.photosInView().range.lowerBound
        let (photo, gone) = (browser.shown[first + 1], browser.shown[first + 2])
        model.selectItem(photo)
        await app.settle()
        let place = try app.cellFrame(ofItem: first + 1)

        try browser.label(.red, Array(all.prefix(6)))
        try browser.label(nil, [gone])
        await model.afterEarlierChanges { _ in }.value
        await browser.finishComparing()
        try #require(model.canUpdatePhotos)
        await app.settle()
        #expect(try app.cellFrame(ofItem: first + 1) == place)
        await model.updatePhotos()
        await app.settle()
        let index = try #require(browser.shown.firstIndex(of: photo))
        #expect(index == first + 7)
        #expect(!browser.shown.contains(gone))
        #expect(try app.cellFrame(ofItem: index).minY == place.minY)
        #expect(model.selectedItemID == photo)
    }

    @Test(arguments: [FolderSortOrder.filename, .random], [false, true])
    func anUpdateKeepsTheActivePhotoOrGivesItsPlaceToTheNextOne(order: FolderSortOrder, isGone: Bool) async throws {
        let browser = try await ShuffledBrowser(order: order)
        defer { browser.remove() }
        let model = browser.model
        browser.comparison.wait = { _ in }
        for number in 0..<150 {
            try browser.save(1_000 + Int64(number), as: String(format: "a%03d.jpg", number), in: browser.trip, hasFile: true)
        }
        try browser.label(.red, try browser.ids(in: browser.trip))
        await model.openCollection(try await browser.create("Red", .label(.red)))
        let app = await HostedApp(model, size: NSSize(width: 900, height: 600))
        defer { app.close() }
        let shown = browser.shown
        model.selectItem(shown[80])
        await app.settle()
        // Away from the middle, where a photo comes that I go to.
        try await app.scrollGrid(by: 40)
        let strip = try #require(app.filmstrip)
        let clip = try #require(strip.enclosingScrollView).contentView
        clip.scroll(to: NSPoint(x: clip.bounds.minX + 130, y: 0))
        await app.settle()
        try #require(try app.photosInView().range.contains(80))
        let (height, place) = (try app.cellFrame(ofItem: 80).maxY, try app.cellFrame(ofItem: 80, in: strip).minX)

        try browser.label(nil, Array(shown[60..<(isGone ? 82 : 80)]))
        await model.afterEarlierChanges { _ in }.value
        await browser.finishComparing()
        await model.updatePhotos()
        await app.settle()
        let active = shown[isGone ? 82 : 80]
        #expect(model.selectedItemID == active)
        let index = try #require(browser.shown.firstIndex(of: active))
        #expect(index == 60)
        #expect(abs(try app.cellFrame(ofItem: index).maxY - height) < 1)
        #expect(abs(try app.cellFrame(ofItem: index, in: strip).minX - place) < 1)
    }

    /// The next ones that are left take their place.
    @Test func anUpdateWithoutAnyOfThePhotosInView() async throws {
        let browser = try await ShuffledBrowser(order: .filename)
        defer { browser.remove() }
        let model = browser.model
        browser.comparison.wait = { _ in }
        for number in 0..<90 {
            try browser.save(1_000 + Int64(number), as: String(format: "a%02d.jpg", number), in: browser.trip, hasFile: true)
        }
        try browser.label(.red, try browser.ids(in: browser.trip))
        await model.openCollection(try await browser.create("Red", .label(.red)))
        let app = await HostedApp(model, size: NSSize(width: 900, height: 600))
        defer { app.close() }
        try await app.scrollGrid(by: 500)
        let inView = try app.photosInView().range
        try #require(inView.lowerBound > 0 && inView.upperBound + 1 < browser.shown.count)
        let next = browser.shown[inView.upperBound + 1]
        let place = try app.cellFrame(ofItem: inView.lowerBound)

        try browser.label(nil, Array(browser.shown[inView]))
        await model.afterEarlierChanges { _ in }.value
        await browser.finishComparing()
        try #require(browser.comparison.changes?.leavingCount == inView.count)
        await app.settle()
        let height = try app.cellFrame(ofItem: inView.lowerBound).minY
        #expect(height == place.minY)
        await model.updatePhotos()
        await app.settle()
        #expect(browser.shown[inView.lowerBound] == next)
        #expect(abs(try app.cellFrame(ofItem: inView.lowerBound).minY - height) < 1)
    }

    @Test(arguments: [false, true])
    func anUpdateThatLeavesNothing(inLoupeView: Bool) async throws {
        let browser = try await ShuffledBrowser(order: .filename)
        defer { browser.remove() }
        let model = browser.model
        let shown = try await browser.openItaly().shown
        let app = await HostedApp(model, size: NSSize(width: 1_200, height: 850))
        defer { app.close() }
        model.selectItem(shown[1])
        if inLoupeView {
            model.openLoupe()
            await waitUntil { app.largePhoto != nil }
        }
        try browser.label(nil, shown)
        await model.afterEarlierChanges { _ in }.value
        await browser.finishComparing()
        try #require(browser.comparison.changes?.leavingCount == 4)
        await model.updatePhotos()
        await app.settle()
        #expect(browser.shown.isEmpty && model.selection.isEmpty && model.loupe == nil)
        #expect(try app.texts().contains("No photo fits the rules of this collection."))
        #expect(model.spokenText?.text == "Showing what fits now, 0 photos")
        #expect(browser.comparison.fit == .allFit)
    }

    /// As with a filter that hides it.
    ///
    /// - Parameters:
    ///   - gone: The places of the photos that leave.
    ///   - active: One of them, which is active.
    ///   - other: Another photo that is selected too.
    ///   - next: The one that is active then.
    @Test(arguments: [
        ([1], 1, nil, 2), ([1, 2], 1, nil, 3), ([3], 3, nil, 2), ([2, 3], 3, nil, 1), ([1], 1, 3, 3), ([2], 2, 0, 0),
    ] as [([Int], Int, Int?, Int)], [false, true])
    func anUpdateWithoutTheActivePhoto(photos: ([Int], Int, Int?, Int), inLoupeView: Bool) async throws {
        let (gone, active, other, next) = photos
        let browser = try await ShuffledBrowser(order: .filename)
        defer { browser.remove() }
        let model = browser.model
        let shown = try await browser.openItaly().shown
        let app = await HostedApp(model, size: NSSize(width: 1_200, height: 850))
        defer { app.close() }
        model.selectItem(shown[active])
        if let other { model.toggleItem(shown[other]) }
        try #require(model.selectedItemID == shown[active])
        if inLoupeView {
            model.openLoupe()
            await waitUntil { app.largePhoto != nil }
        }
        try browser.label(nil, gone.map { shown[$0] })
        await model.afterEarlierChanges { _ in }.value
        await browser.finishComparing()
        try #require(model.canUpdatePhotos)
        await model.updatePhotos()
        await app.settle()
        #expect(browser.shown == shown.indices.filter { !gone.contains($0) }.map { shown[$0] })
        #expect(model.selection == MediaSelection(shown[next]))
        #expect((model.loupe != nil) == inLoupeView)
        if inLoupeView {
            let name = try browser.item(shown[next]).displayName
            #expect(app.largePhoto?.accessibilityLabel()?.contains(name) == true)
        }
    }

    /// There is no next one, only new ones.
    @Test func anUpdateThatLeavesOnlyNewPhotosGoesBackToTheGrid() async throws {
        let browser = try await ShuffledBrowser(order: .filename)
        defer { browser.remove() }
        let model = browser.model
        let shown = try await browser.openItaly().shown
        model.selectItem(shown[1])
        model.openLoupe()
        try browser.label(nil, shown)
        let new = try browser.ids(in: browser.other)[0]
        try browser.label(.red, [new])
        await model.afterEarlierChanges { _ in }.value
        await browser.finishComparing()
        await model.updatePhotos()
        #expect(browser.shown == [new])
        #expect(model.selection.isEmpty && model.loupe == nil)
    }

    @Test func anUpdateWithoutASelectionSelectsNothing() async throws {
        let browser = try await ShuffledBrowser(order: .filename)
        defer { browser.remove() }
        let model = browser.model
        let shown = try await browser.openItaly().shown
        await browser.setLabel(.blue, of: shown[1])
        await browser.finishComparing()
        model.openLoupe()
        model.selectItem(nil)
        await model.updatePhotos()
        #expect(browser.shown.count == 3 && model.selection.isEmpty && model.loupe != nil)
    }

    /// The next photo is looked for in the background.
    @Test func whatISelectDuringAnUpdateCounts() async throws {
        let browser = try await ShuffledBrowser(order: .filename)
        defer { browser.remove() }
        let model = browser.model
        let shown = try await browser.openItaly().shown
        await browser.setLabel(.blue, of: shown[3])
        await browser.setLabel(.blue, of: shown[0])
        await browser.finishComparing()
        try #require(model.canUpdatePhotos)
        // Another one that leaves.
        model.filtering.whilePlacing = {
            model.filtering.whilePlacing = nil
            model.selectItem(shown[3])
        }
        await model.updatePhotos()
        #expect(browser.shown == [shown[1], shown[2]])
        #expect(model.selection == MediaSelection(shown[2]))
    }

    /// - Parameter isUpdate: An update was running when I closed the window. Or else there is
    ///   only a change, which isn't compared before the window is back.
    @Test(arguments: [false, true])
    func whatFailsIsSaidOnceTheWindowIsBack(isUpdate: Bool) async throws {
        let browser = try await ShuffledBrowser(order: .filename)
        defer { browser.remove() }
        let model = browser.model
        let announcements = RecordedAnnouncements()
        defer { announcements.stop() }
        let shown = try await browser.openItaly().shown
        let catalog = try browser.watchComparisons()
        await browser.setLabel(.blue, of: shown[1])
        await browser.finishComparing()
        let app = await HostedApp(model)
        _ = await announcements.said(in: app)
        let error: CollectionActionError
        if isUpdate {
            error = .couldNotUpdate(name: "Italy")
            let update = try await browser.startHeld { await $0.updatePhotos() }
            app.closeForGood()
            await app.settle()
            browser.catalog.setOrderFailure(CatalogError.storageFailure)
            browser.catalog.release()
            await update.value
            try #require(model.collections.error == error)
        } else {
            error = .couldNotCompare(name: "Italy")
            app.closeForGood()
            await app.settle()
            catalog.setFails(true)
            await browser.setLabel(.blue, of: shown[2])
            await model.leaveTurns()
            #expect(model.collections.error == nil && catalog.searchCount == 1)
        }
        #expect(await announcements.said(in: app) == [], "nobody could read it")

        let next = await HostedApp(model)
        defer { next.closeForGood() }
        await browser.finishComparing()
        let said = await announcements.said(in: next)
        #expect(model.collections.error == error)
        #expect(said.count { $0.contains(error.userMessage) } == 1)
    }

    @Test func aComparisonThatFailedHasAButtonToTryAgain() async throws {
        let browser = try await ShuffledBrowser(order: .filename)
        defer { browser.remove() }
        let model = browser.model
        let shown = try await browser.openItaly().shown
        let catalog = try browser.watchComparisons()
        let app = await HostedApp(model, size: NSSize(width: 1_200, height: 850))
        defer { app.close() }
        catalog.setFails(true)
        await browser.setLabel(.blue, of: shown[1])
        await browser.finishComparing()
        await app.settle()
        catalog.setFails(false)
        let button = try #require(try app.element("AXButton", "Try Again to Compare the Smart Collection"))
        _ = button.perform(NSSelectorFromString("accessibilityPerformPress"))
        await browser.finishComparing()
        #expect(model.canUpdatePhotos)
    }
}
#endif
