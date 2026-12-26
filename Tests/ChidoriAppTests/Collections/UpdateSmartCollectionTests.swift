// Scenarios: features/collections/open-a-smart-collection.feature
#if DEBUG
import AppKit
import SwiftUI
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

/// The real catalog, but a test can make a comparison fail or hold it up, and count them.
private final class ComparedCatalog: SmartCollectionCatalog, @unchecked Sendable {
    let gate = AppTestGate()
    private let base: any SmartCollectionCatalog
    private let lock = NSLock()
    private var searches = 0
    private var fails = false
    private var isHeld = false

    init(_ base: any SmartCollectionCatalog) { self.base = base }

    var searchCount: Int { lock.withLock { searches } }
    func setFails(_ fails: Bool) { lock.withLock { self.fails = fails } }
    func hold() { lock.withLock { isHeld = true } }

    func itemIDs(inSmartCollection id: Int64) async throws -> [Int64] {
        let (fails, isHeld) = lock.withLock {
            searches += 1
            return (self.fails, self.isHeld)
        }
        if isHeld { await gate.wait() }
        try Task.checkCancellation()
        if fails { throw CatalogError.storageFailure }
        return try await base.itemIDs(inSmartCollection: id)
    }

    func collectionTree() throws -> CollectionTree { try base.collectionTree() }
    func smartCollections() throws -> [CollectionReference] { try base.smartCollections() }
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
    var comparison: CollectionComparison { model.collections.comparison }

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

    /// Returns once chidori knows whether something is different, or that it can't find out.
    func finishComparing() async { await waitUntil { self.comparison.isUpToDate } }

    func setLabel(_ label: ChidoriDomain.Label?, of photo: Int64) async {
        model.selectItem(photo)
        await model.setSelectedItemLabel(label)
    }
}

// MARK: - What Update would do

@MainActor
@Test func labelingTellsWhatUpdateWouldDo() async throws {
    let browser = try await ShuffledBrowser(order: .filename)
    defer { browser.remove() }
    let model = browser.model
    let shown = try await browser.openItaly().shown
    #expect(!model.canUpdateCollection)

    await browser.setLabel(.blue, of: shown[1])
    await browser.finishComparing()
    #expect(model.canUpdateCollection)
    #expect(browser.comparison.changes == CollectionChanges(leavingCount: 1, arrivingCount: 0))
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
    #expect(!model.canUpdateCollection && browser.comparison.changes == nil)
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

@MainActor
@Test func whatACheckFindsIsCompared() async throws {
    let browser = try await ShuffledBrowser(order: .filename)
    defer { browser.remove() }
    let model = browser.model
    let shown = try await browser.openItaly().shown
    try browser.label(.red, try browser.ids(in: browser.trip).suffix(2))
    await model.loadLibrary(using: browser.environment, refreshing: .contents)
    await browser.finishComparing()
    #expect(browser.comparison.changes == CollectionChanges(leavingCount: 0, arrivingCount: 2))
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
    #expect(browser.comparison.changes == CollectionChanges(leavingCount: 0, arrivingCount: 4))
    #expect(browser.shown == shown)
}

@Test(arguments: [
    (1, 0, "1 photo no longer fits"), (3, 0, "3 photos no longer fit"),
    (0, 1, "1 new photo fits"), (0, 12, "12 new photos fit"),
    (1, 1, "1 photo no longer fits, 1 new one does"), (3, 12, "3 photos no longer fit, 12 new ones do"),
])
func theTextSaysHowMany(leaving: Int, arriving: Int, text: String) {
    #expect(CollectionText.changes(CollectionChanges(leavingCount: leaving, arrivingCount: arriving)) == text)
}

// MARK: - When it compares

@MainActor
@Test func quickLabelingComparesOnceAfterAPause() async throws {
    let browser = try await ShuffledBrowser(order: .filename)
    defer { browser.remove() }
    let (id, shown) = try await browser.openItaly()
    let (catalog, waits) = (try browser.watchComparisons(), ComparisonWaits())
    browser.comparison.wait = { try await waits.wait($0) }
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
    #expect(browser.comparison.changes == nil && !model.canUpdateCollection)
    #expect(model.spokenText?.text.contains("fit") != true)
}

/// A label that I set while another order is worked out, or before I give that up.
@MainActor
@Test func aChangeBeforeAnotherOrderIsNotForgotten() async throws {
    let browser = try await ShuffledBrowser(order: .filename)
    defer { browser.remove() }
    let model = browser.model
    let shown = try await browser.openItaly().shown
    let waits = ComparisonWaits()
    browser.comparison.wait = { try await waits.wait($0) }
    await browser.setLabel(.blue, of: shown[1])
    let order = try await browser.startHeld { await $0.setFolderSortOrder(.dateAdded) }
    waits.open()
    await model.cancelOrder()
    await order.value
    browser.catalog.release()
    #expect(browser.shown == shown)
    await browser.finishComparing()
    #expect(model.canUpdateCollection)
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
    try #require(browser.comparison.changes == CollectionChanges(leavingCount: 1, arrivingCount: 2))

    await model.updateCollection()
    let stayed = shown.filter { $0 != shown[1] }
    #expect(Set(browser.shown) == Set(stayed + new) && browser.shown.count == 5)
    #expect(browser.shown.filter { !new.contains($0) } == stayed)
    if order == .random { #expect(browser.shown.prefix(3) == stayed[...]) }
    #expect(model.selection.itemIDs == [shown[2]] && model.selectedItemID == shown[2])
    #expect(!model.canUpdateCollection)
    #expect(model.spokenText?.text == "Updated the collection, 5 photos")
    #expect(model.openContents?.source == .collection(id))

    // It can say so again.
    await browser.setLabel(.blue, of: shown[2])
    await browser.finishComparing()
    try #require(model.canUpdateCollection)
    #expect(model.spokenText?.text == "1 photo no longer fits")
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
    try #require(model.canUpdateCollection)
    let update = try await browser.startHeld { await $0.updateCollection() }
    #expect(!model.canUpdateCollection, "one at a time")
    await browser.setLabel(.blue, of: shown[2])
    browser.catalog.release()
    await update.value
    #expect(browser.shown.count == 3)
    await browser.finishComparing()
    try #require(model.canUpdateCollection)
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
    try #require(model.canUpdateCollection)
    let update = try await browser.startHeld { await $0.updateCollection() }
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
    #expect(browser.shown == shown && !model.canUpdateCollection)

    model.collections.error = nil
    let catalog = try browser.watchComparisons()
    await browser.setLabel(.blue, of: shown[1])
    await browser.finishComparing()
    #expect(catalog.searchCount == 1 && model.collections.error == nil)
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
    #expect(model.canUpdateCollection)
}

@MainActor
@Test func anUpdateThatFailsChangesNothingAndCanBeTriedAgain() async throws {
    let browser = try await ShuffledBrowser(order: .filename)
    defer { browser.remove() }
    let model = browser.model
    let shown = try await browser.openItaly().shown
    await browser.setLabel(.blue, of: shown[1])
    await browser.finishComparing()
    try #require(model.canUpdateCollection)
    for _ in 0..<2 {
        browser.catalog.setOrderFailure(CatalogError.storageFailure)
        await model.updateCollection()
        #expect(model.collections.error?.userMessage == "Couldn't update the smart collection “Italy”. Try again.")
        #expect(browser.shown == shown && model.canUpdateCollection)
    }
    browser.catalog.setOrderFailure(nil)
    await model.updateCollection()
    #expect(browser.shown.count == 3 && model.collections.error == nil)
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
        func menuIsGray() -> Bool { grayItems(NSHostingMenu(rootView: GridMenuItems(model: model)))["Update Collection"] != nil }
        #expect(menuIsGray())

        let shown = try await browser.openItaly().shown
        await app.settle()
        #expect(try app.controls(["AXCheckBox"])["Show Photos in Subfolders"] == nil)
        #expect(try app.buttons()["Update Collection"] == switchPlace)
        #expect(try app.menus()["Filename"] == sortPlace)
        func button() throws -> NSObject { try #require(try app.element("AXButton", "Update Collection")) }
        #expect(try button().value(forKey: "accessibilityEnabled") as? Bool == false)
        #expect(try button().value(forKey: "accessibilityValue") as? String == "All photos fit the rules, and no others do.")
        #expect(menuIsGray())

        await browser.setLabel(.blue, of: shown[1])
        await browser.finishComparing()
        await app.settle()
        #expect(try button().value(forKey: "accessibilityEnabled") as? Bool == true)
        #expect(try button().value(forKey: "accessibilityValue") as? String == "1 photo no longer fits")
        #expect(!menuIsGray())
        let place = app.window.convertFromScreen(switchPlace)
        #expect(try app.tooltip(at: NSPoint(x: place.midX, y: place.midY)) == "Update Collection: 1 photo no longer fits")

        try await app.focusButton("Update Collection")
        _ = try button().perform(Selector(("accessibilityPerformPress")))
        await waitUntil { browser.shown.count == 3 }
        await app.settle()
        #expect(try button().value(forKey: "accessibilityEnabled") as? Bool == false)
        app.expectKeyboard(in: try app.grid())

        await model.selectFolder(browser.trip.id)
        await app.settle()
        #expect(try app.buttons()["Update Collection"] == nil)
        #expect(try app.controls(["AXCheckBox"])["Show Photos in Subfolders"] == switchPlace)
    }

    /// The photos in view stay, although others come before them.
    @Test func anUpdateMovesNoPhotoInView() async throws {
        let browser = try await ShuffledBrowser(order: .filename)
        defer { browser.remove() }
        let model = browser.model
        browser.comparison.wait = { _ in }
        for number in 0..<60 {
            try browser.save(1_000 + Int64(number), as: String(format: "a%02d.jpg", number), in: browser.trip)
        }
        let all = try browser.ids(in: browser.trip)
        try browser.label(.red, Array(all.dropFirst(6)))
        await model.openCollection(try await browser.create("Red", .label(.red)))
        let app = await HostedApp(model, size: NSSize(width: 900, height: 600))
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
        try #require(model.canUpdateCollection)
        await app.settle()
        #expect(try app.cellFrame(ofItem: first + 1) == place)
        await model.updateCollection()
        await app.settle()
        let index = try #require(browser.shown.firstIndex(of: photo))
        #expect(index == first + 7)
        #expect(!browser.shown.contains(gone))
        #expect(try app.cellFrame(ofItem: index).minY == place.minY)
        #expect(model.selectedItemID == photo)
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
        _ = button.perform(Selector(("accessibilityPerformPress")))
        await browser.finishComparing()
        #expect(model.canUpdateCollection)
    }
}
#endif
