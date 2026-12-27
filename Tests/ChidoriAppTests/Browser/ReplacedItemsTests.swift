// Scenarios: features/browsing/selection.feature, features/browsing/filtered-photos-stay.feature,
// features/collections/open-a-smart-collection.feature
import Foundation
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

// MARK: - What is known when

/// Items 1 to 9 are in the folder. A check says that 8 stands for the photo of 3 now.
struct ReplacedItemsTests {
    private static let without3: [Int64] = [1, 2, 4, 5, 6, 7, 8, 9]
    private static let all = Array(1...9 as ClosedRange<Int64>)
    private let before: ReplacedItems.Moment
    private var items = ReplacedItems()

    init() {
        before = items.now
        items.report([3: 8])
    }

    @Test mutating func theFirstOrderWithoutTheOldItemHasTheOther() {
        #expect(items.replacements().isEmpty && items.undecidedIDs == [3])
        items.orderWasRead(Self.without3, after: items.now)
        #expect(items.replacements() == [3: 8] && items.undecidedIDs.isEmpty)
        items.viewShows(Self.without3)
        #expect(items.isEmpty)
    }

    @Test mutating func anItemThatIsThereIsNotReplacedLater() {
        items.orderWasRead(Self.all, after: items.now)
        #expect(items.isEmpty)
        items.orderWasRead(Self.without3, after: items.now)
        #expect(items.isEmpty)
    }

    @Test mutating func anOrderFromBeforeTheCheckDecidesNothing() {
        items.orderWasRead(Self.all, after: before)
        items.viewShows(Self.all)
        #expect(items.undecidedIDs == [3])
        items.orderWasRead(Self.without3, after: items.now)
        #expect(items.replacements() == [3: 8])
    }

    /// The moment of an order counts, also if other things were reported since.
    @Test mutating func eachReportHasItsOwnOrder() {
        let between = items.now
        items.report([5: 9])
        items.orderWasRead(Self.all, after: between)
        #expect(items.undecidedIDs == [5])
        items.orderWasRead(Self.all, after: items.now)
        #expect(items.isEmpty)
    }

    /// While the filter looks through one order, the next one comes.
    @Test(arguments: [all, [1, 2, 4, 5, 6, 7, 9]])
    mutating func whatWaitsForTheFilterIsStillComparedWithTheNextOrder(next: [Int64]) {
        items.orderWasRead(Self.without3, after: items.now)
        items.orderWasRead(Self.without3, after: items.now)
        #expect(items.confirmed == [3: 8])
        items.orderWasRead(next, after: items.now)
        #expect(items.isEmpty)
        items.orderWasRead(Self.without3, after: items.now)
        #expect(items.isEmpty)
    }

    @Test mutating func anItemThatACollectionLeavesOutIsNotGone() {
        items.orderWasRead(Self.without3, after: items.now, isOfCollection: true)
        #expect(items.isEmpty)
    }

    @Test mutating func anItemThatIsStillInViewWaitsForItsPlace() {
        items.orderWasRead(Self.without3, after: items.now)
        items.viewShows([2, 3])
        #expect(items.replacements() == [3: 8])
        items.viewShows([2, 8])
        #expect(items.isEmpty)
    }

    @Test mutating func beforeAnyOrderOnlyThoseThatAreGoneAreReplaced() {
        items.report([5: 9])
        #expect(items.replacements(alsoFor: [3]) == [3: 8])
        items.areThere([5])
        #expect(items.undecidedIDs == [3])
    }

    /// The other one can come back later too, and nobody knows what it stands for then.
    @Test mutating func anOrderWithoutBothDecidesForGood() {
        items.orderWasRead([1, 2], after: items.now)
        items.orderWasRead(Self.without3, after: items.now)
        #expect(items.isEmpty)
    }

    @Test mutating func aNewReportTakesThePlaceOfTheOldOne() {
        items.orderWasRead(Self.without3, after: items.now)
        items.report([3: 9])
        #expect(items.replacements().isEmpty && items.undecidedIDs == [3])
        items.orderWasRead(Self.without3, after: items.now)
        #expect(items.replacements() == [3: 9])
    }
}

// MARK: - In the window

/// How I see the photos while a check finds something.
struct ViewDuringACheck: CustomTestStringConvertible {
    var order = FolderSortOrder.filename
    var showsSubfolders = false
    var isFiltered = false

    static let all = [FolderSortOrder.filename, .random].flatMap { order in
        [false, true].flatMap { showsSubfolders in
            [false, true].map { Self(order: order, showsSubfolders: showsSubfolders, isFiltered: $0) }
        }
    }

    var testDescription: String {
        "\(order)\(showsSubfolders ? ", with subfolders" : "")\(isFiltered ? ", filtered" : "")"
    }
}

@MainActor
private func open(_ view: ViewDuringACheck) async throws -> ShuffledBrowser {
    let browser = try await ShuffledBrowser(order: view.order, showsSubfolders: view.showsSubfolders)
    browser.comparison.wait = { _ in }
    if view.isFiltered { await browser.model.filter(labels: [nil]) }
    return browser
}

@MainActor
private extension ShuffledBrowser {
    func refresh() async {
        await model.refreshLibrary()
        await model.waitForFilter()
        await finishComparing()
    }

    /// The photo goes for good, and nobody says that another item stands for it.
    func requireNothingTakesThePlace(of photo: Int64, not other: Int64) async throws {
        #expect(model.selection == MediaSelection(photo))
        try move(photo, to: self.other)
        await refresh()
        #expect(!shown.contains(photo) && model.selection.isEmpty)
        await model.setSelectedItemLabel(.red)
        #expect(try item(other).colorLabel == nil)
    }
}

/// It was back in its place before the window looked. By the time it really goes, the other item can
/// stand for a photo that I never chose.
@MainActor
@Test(arguments: ViewDuringACheck.all)
func aPhotoThatCameBackHasNoReplacementLater(view: ViewDuringACheck) async throws {
    let browser = try await open(view)
    defer { browser.remove() }
    let shown = browser.shown
    browser.model.selectItem(shown[4])
    browser.report(shown[9], for: shown[4])
    await browser.refresh()
    try await browser.requireNothingTakesThePlace(of: shown[4], not: shown[9])
}

/// What I ask for while a check finds something.
enum OrderDuringACheck: CaseIterable {
    case otherOrder, shuffle, subfolders

    @MainActor
    func ask(_ model: AppModel) async {
        switch self {
        case .otherOrder: await model.setFolderSortOrder(.dateAdded)
        case .shuffle: await model.reshuffleCurrentFolder()
        case .subfolders: await model.setShowsSubfolders(!model.showsSubfolders)
        }
    }
}

@MainActor
private extension ShuffledBrowser {
    /// Another order has read its photos already. Then a check finds something, and the window
    /// refreshes.
    func refresh(during order: OrderDuringACheck, _ check: () throws -> Void) async throws {
        let asked = try await startHeld(order.ask)
        try check()
        let refresh = Task { await model.refreshLibrary() }
        await waitUntil { self.model.orderRefreshTask != nil }
        // The refresh of the new order has to wait until that is shown. A sorted one isn't held.
        catalog.hold(refreshes: true)
        await asked.value
        catalog.release()
        await refresh.value
        await model.waitForFilter()
        await finishComparing()
    }
}

@MainActor
@Test(arguments: OrderDuringACheck.allCases, [false, true])
func aPhotoThatCameBackBeforeAnotherOrderHasNoReplacementLater(order: OrderDuringACheck, isFiltered: Bool) async throws {
    let browser = try await open(ViewDuringACheck(order: .random, showsSubfolders: true, isFiltered: isFiltered))
    defer { browser.remove() }
    // Also in view without the photos of subfolders.
    let photos = try browser.ids(in: browser.trip)
    browser.model.selectItem(photos[4])
    try await browser.refresh(during: order) { browser.report(photos[9], for: photos[4]) }
    try await browser.requireNothingTakesThePlace(of: photos[4], not: photos[9])
}

/// The order that comes first has read its photos before the check, so it still has the old one.
@MainActor
@Test(arguments: OrderDuringACheck.allCases, [false, true])
func aRecognizedPhotoStaysSelectedInAnOrderFromBefore(order: OrderDuringACheck, isFiltered: Bool) async throws {
    let browser = try await open(ViewDuringACheck(order: .random, showsSubfolders: true, isFiltered: isFiltered))
    defer { browser.remove() }
    let photos = try browser.ids(in: browser.trip)
    browser.model.selectItem(photos[4])
    try await browser.refresh(during: order) {
        try browser.move(photos[4], to: browser.other)
        browser.report(photos[9], for: photos[4])
    }
    #expect(!browser.shown.contains(photos[4]))
    #expect(browser.model.selection == MediaSelection(photos[9]))
}

/// I label a photo that doesn't fit then, and choose Update Photos. The next one follows, as always.
@MainActor
@Test(arguments: [FolderSortOrder.filename, .random], [false, true])
func afterUpdatePhotosTheNextPhotoFollows(order: FolderSortOrder, isStillRefreshing: Bool) async throws {
    // With subfolders, any order comes from a session, which the test can hold.
    let browser = try await open(ViewDuringACheck(order: order, showsSubfolders: isStillRefreshing, isFiltered: true))
    defer { browser.remove() }
    let model = browser.model
    let shown = browser.shown
    model.selectItem(shown[4])
    browser.report(shown[9], for: shown[4])
    browser.catalog.hold(orders: isStillRefreshing, refreshes: isStillRefreshing)
    let refresh = Task { await model.refreshLibrary() }
    if isStillRefreshing {
        await waitUntil { browser.catalog.isHolding }
    } else {
        await refresh.value
        await model.waitForFilter()
    }
    await model.setSelectedItemLabel(.red)
    await browser.finishComparing()
    await model.updatePhotos()
    #expect(!browser.shown.contains(shown[4]))
    #expect(model.selection == MediaSelection(shown[5]))
    browser.catalog.release()
    await refresh.value
    await model.waitForFilter()
    #expect(model.selection == MediaSelection(shown[5]))
}

/// Before the window refreshes, I choose a filter. That notices that the photo is there.
@MainActor
@Test func aPhotoThatAFilterFoundInItsPlaceHasNoReplacementLater() async throws {
    let browser = try await ShuffledBrowser(order: .filename)
    defer { browser.remove() }
    browser.comparison.wait = { _ in }
    let shown = browser.shown
    browser.model.selectItem(shown[4])
    browser.report(shown[9], for: shown[4])
    await browser.model.filter(labels: [nil])
    try await browser.requireNothingTakesThePlace(of: shown[4], not: shown[9])
}

/// While the filter looks through the photos without the one that is gone, it comes back.
@MainActor
@Test func aPhotoThatComesBackDuringASearchIsNotReplaced() async throws {
    let browser = try await ShuffledBrowser(order: .filename)
    defer { browser.remove() }
    let model = browser.model
    let all = browser.shown
    let (photo, other) = (all[4], all[9])
    try browser.label(.red, [other])
    await model.filter(labels: [nil])
    model.selectItem(photo)
    let probe = try #require(model.probeFilter())
    let gate = AppTestGate()
    defer { gate.open() }
    probe.holdNextSearch(with: gate)
    try browser.move(photo, to: browser.other)
    browser.report(other, for: photo)
    await model.refreshLibrary()
    await waitUntil { probe.searches.count == 1 }
    try browser.move(photo, to: browser.trip)
    await model.refreshLibrary()
    gate.open()
    await model.waitForFilter()
    #expect(Set(browser.shown) == Set(all).subtracting([other]))
    #expect(!model.selection.contains(other))
}

/// When the window refreshes after the check.
enum RefreshOfACollection: CaseIterable {
    case never, atOnce, duringAnotherOrder
}

/// A photo that a smart collection doesn't find anymore isn't gone: here, I gave it a label.
@MainActor
@Test(arguments: RefreshOfACollection.allCases)
func afterUpdatingASmartCollectionTheNextPhotoFollows(refresh: RefreshOfACollection) async throws {
    let browser = try await ShuffledBrowser(order: refresh == .duringAnotherOrder ? .random : .filename)
    defer { browser.remove() }
    let model = browser.model
    browser.comparison.wait = { _ in }
    await model.openCollection(try await browser.create("Without label", .label(nil)))
    try browser.requireOpen("Without label")
    let photos = try browser.ids(in: browser.trip)
    model.selectItem(photos[4])
    let asked = refresh == .duringAnotherOrder
        ? try await browser.startHeld { await $0.setFolderSortOrder(.filename) } : nil
    browser.report(photos[9], for: photos[4])
    if refresh != .never { await model.refreshLibrary() }
    browser.catalog.release()
    await asked?.value
    #expect(model.selection == MediaSelection(photos[4]))
    await model.setSelectedItemLabel(.red)
    await browser.finishComparing()
    await model.updatePhotos()
    #expect(!browser.shown.contains(photos[4]))
    #expect(model.selection == MediaSelection(photos[5]))
}
