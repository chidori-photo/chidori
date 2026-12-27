// Scenarios: features/browsing/filter-bar.feature
#if DEBUG
import AppKit
import SwiftUI
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

private let choices = [
    "Any rating", "-", "1 star or more", "2 stars or more", "3 stars or more", "4 stars or more", "5 stars", "-",
    "No rating", "Rejected", "Not rejected",
]

@MainActor
private extension HostedApp {
    /// The submenu in the View menu, as macOS shows it now.
    func ratingMenu() throws -> [NSMenuItem] {
        let menu = NSHostingMenu(rootView: GridMenuItems(model: model))
        menu.update()
        let submenu = try #require(menu.items.first { $0.title == "Filter by Rating" }?.submenu)
        submenu.update()
        return submenu.items
    }

    func chooseRating(_ title: String) async throws {
        let item = try #require(try ratingMenu().first { $0.title == title }, "\(title)")
        #expect(NSApplication.shared.sendAction(try #require(item.action), to: item.target, from: item))
        await model.waitForFilter()
        await settle()
    }

    var names: [String] { model.openContents?.items.map(\.displayName) ?? [] }
}

extension WindowTests {
    @Test(arguments: [false, true])
    func theBarAndTheMenuFilterByRating(isLoupe: Bool) async throws {
        let model = PreviewFixtures.makeModel()
        try model.seed(["beach.jpg": .rejected, "clip.mkv": .stars(.one), "forest.jpg": .stars(.three), "harbor.jpg": .stars(.five)])
        let app = await HostedApp(model, size: NSSize(width: 1_440, height: 850))
        defer { app.close() }
        let all = app.names
        model.selectItem(try model.itemID("harbor.jpg"))
        if isLoupe { model.openLoupe() }
        model.toggleFilterBar()
        await app.settle()
        #expect(try app.ratingMenu().map { $0.isSeparatorItem ? "-" : $0.title } == choices)
        func bar() throws -> [String: NSRect] {
            try app.controls(["AXMenuButton", "AXPopUpButton", "AXButton"], inside: "Filter")
        }
        func checked() throws -> [String] { try app.ratingMenu().filter { $0.state == .on }.map(\.title) }
        /// What VoiceOver says is chosen in the bar.
        func value() throws -> String? {
            let menu = try #require(["AXMenuButton", "AXPopUpButton"].lazy
                .compactMap { try? app.element($0, "Rating") }.first)
            return menu.value(forKey: "accessibilityValue") as? String
        }
        let places = try bar()
        #expect(places["Rating"] != nil)
        #expect(try checked() == ["Any rating"] && value() == "Any rating")

        for (title, expected) in [
            ("1 star or more", ["clip.mkv", "forest.jpg", "harbor.jpg"]),
            ("3 stars or more", ["forest.jpg", "harbor.jpg"]), ("5 stars", ["harbor.jpg"]),
            ("No rating", ["missing.jpg", "notes.xyz", "sunset.jpg"]), ("Rejected", ["beach.jpg"]),
            ("Not rejected", all.filter { $0 != "beach.jpg" }), ("Any rating", all),
        ] {
            try await app.chooseRating(title)
            #expect(app.names == expected, "\(title)")
            #expect(try checked() == [title] && value() == title)
            #expect(try places.allSatisfy { try bar()[$0.key]?.minX == $0.value.minX }, "\(title)")
        }
        try await app.chooseRating("5 stars")
        try await app.pressButton("Clear Filter")
        await model.waitForFilter()
        await app.settle()
        #expect(app.names == all)
        #expect(try checked() == ["Any rating"])
    }

    /// The control keeps its width, so the longest choice needs room in it.
    @Test(arguments: [false, true])
    func everyRatingFitsIntoTheBar(isShort: Bool) throws {
        let model = PreviewFixtures.makeModel()
        for rating in [nil] + FilterText.ratings {
            model.filtering.chosen.rating = rating
            let control = FilterRatingMenu(model: model, isShort: isShort)
            let needed = NSHostingView(
                rootView: control.menu.fixedSize().controlSize(.small).font(.role(.explanation))).fittingSize.width
            #expect(needed > 20 && needed <= control.width, "\(rating.map(FilterText.rating) ?? "any"): \(needed)")
        }
    }

    @Test func aRatingFromTheMenuLeavesTheBarHidden() async throws {
        let model = PreviewFixtures.makeModel()
        try model.seed(["forest.jpg": .stars(.three)])
        let app = await HostedApp(model, size: NSSize(width: 1_440, height: 850))
        defer { app.close() }
        try await app.chooseRating("3 stars or more")
        #expect(!model.filtering.showsBar)
        #expect(try app.texts().contains("Filter: 3 stars or more"))
        #expect(try app.texts().contains("1 of 7 photos"))
        model.selectedSource = nil
        await app.settle()
        #expect(try app.ratingMenu().allSatisfy { !$0.isEnabled })
    }
}

// MARK: - Rating while a filter is on

@MainActor
@Test(arguments: [false, true], [false, true])
func ratingGoesOnWithTheNextPhotoAndSkipsNone(isLoupe: Bool, goesOn: Bool) async throws {
    let browser = try await ShuffledBrowser(order: .filename)
    defer { browser.remove() }
    let model = browser.model
    let all = browser.shown
    await model.filter(rating: .unrated)
    model.selectItem(all[2])
    if isLoupe { model.openLoupe() }
    for next in [3, 4, 5] {
        await model.rate(.rejected, goesOn: goesOn)
        #expect(model.selection == MediaSelection(all[next]))
        #expect((model.loupe != nil) == isLoupe)
    }
    #expect(browser.shown == all.filter { ![all[2], all[3], all[4]].contains($0) })
    #expect(try all.filter { try browser.item($0).rating == .rejected } == Array(all[2...4]))
    await model.takeBack(.undo).value
    #expect(browser.shown == all.filter { ![all[2], all[3]].contains($0) }, "it is back in its place")
    await model.takeBack(.redo).value
    #expect(browser.shown == all.filter { ![all[2], all[3], all[4]].contains($0) })
}

@MainActor
@Test func aRejectedPhotoStaysUntilIFilter() async throws {
    let browser = try await ShuffledBrowser(order: .filename)
    defer { browser.remove() }
    let model = browser.model
    let all = browser.shown
    model.selectItem(all[3])
    await model.rate(.rejected)
    #expect(browser.shown == all && model.selectedItemID == all[3])
    await model.filter(rating: .notRejected)
    #expect(browser.shown == all.filter { $0 != all[3] })
    model.clearFilter()
    await model.waitForFilter()
    #expect(browser.shown == all)
}

/// Otherwise a second key would rate a photo that is about to disappear, although I mean the
/// next one.
@MainActor
@Test func noPhotoIsRatedWhileTheOneBeforeIsStillInView() async throws {
    let browser = try await ShuffledBrowser(order: .filename)
    defer { browser.remove() }
    let model = browser.model
    let all = browser.shown
    await model.filter(rating: .unrated)
    model.selectItem(all[0])
    let probe = try #require(model.probeFilter())
    let gate = AppTestGate()
    defer { gate.open() }
    probe.holdNextSearch(with: gate)
    model.rateSelectedPhotos(.rejected)
    let first = try #require(model.newestChange)
    await waitUntil { probe.searches.count == 1 }
    model.rateSelectedPhotos(.stars(.three))
    #expect(model.ratingError == .stillChanging)
    gate.open()
    await first.value
    #expect(model.selectedItemID == all[1])
    #expect(try all.map { try browser.item($0).rating } == all.map { $0 == all[0] ? .rejected : .unrated })
}

@MainActor
@Test func aRatingThatTheFilterIgnoresNeedsNoSearch() async throws {
    let browser = try await ShuffledBrowser(order: .filename)
    defer { browser.remove() }
    let model = browser.model
    await model.filter(labels: [nil])
    let probe = try #require(model.probeFilter())
    let shown = browser.shown
    model.selectItem(shown[0])
    await model.rate(.rejected)
    await model.takeBack(.undo).value
    #expect(probe.searches.isEmpty)
    #expect(browser.shown == shown)
    // And a label doesn't matter to a filter by rating.
    await model.filter(rating: .unrated)
    let count = probe.searches.count
    await model.setSelectedItemLabel(.red)
    #expect(probe.searches.count == count)
}
#endif
