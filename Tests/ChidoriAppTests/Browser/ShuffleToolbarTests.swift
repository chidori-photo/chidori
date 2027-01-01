// Scenarios: features/browsing/grid-toolbar.feature
#if DEBUG
import AppKit
import SwiftUI
import Testing
import ChidoriDomain
import ChidoriServices
import TestSupport
@testable import ChidoriApp

private let byKind = ShuffleSettings(configuration: .distributed(by: .kind))

@MainActor
private extension HostedApp {
    func shuffleMenu() throws -> NSObject {
        try #require(try element("AXMenuButton", "Shuffle"), "the toolbar has the shuffle menu")
    }

    func reshuffleButton() throws -> NSObject {
        try #require(try element("AXButton", "Reshuffle"), "the toolbar has the button")
    }

    /// What the menus of the grid's toolbar say, from left to right. One with only a symbol
    /// has an empty title. Fails if one is cut off.
    func menuTitles(sourceLocation: SourceLocation = #_sourceLocation) throws -> [String] {
        let end = try photoColumn().end
        func start(_ view: NSView) -> CGFloat { view.convert(NSPoint.zero, to: nil).x }
        // Not those of the right panel.
        let menus = views(NSPopUpButton.self).filter { start($0) < end }.sorted { start($0) < start($1) }
        return try menus.map { menu in
            guard let text = menu.subviews.compactMap({ $0 as? NSTextField }).first else { return "" }
            let needed = try #require(text.cell).cellSize.width
            #expect(
                text.frame.width >= needed, "“\(text.stringValue)” isn't cut off",
                sourceLocation: sourceLocation)
            return text.stringValue
        }
    }

    /// The controls of the grid's toolbar from left to right, in the window.
    func toolbarFrames() throws -> [NSRect] {
        let toolbar = try #require(try element("AXGroup", "Photo toolbar"))
        var frames: [NSRect] = []
        func collect(_ element: NSObject) {
            guard element.responds(to: NSSelectorFromString("accessibilityRole")) else { return }
            if ["AXCheckBox", "AXMenuButton", "AXPopUpButton", "AXButton", "AXSlider", "AXStaticText"].contains(
                element.value(forKey: "accessibilityRole") as? String),
               let frame = element.value(forKey: "accessibilityFrame") as? NSRect {
                frames.append(window.convertFromScreen(frame))
                return
            }
            (element.value(forKey: "accessibilityChildren") as? [NSObject] ?? []).forEach(collect)
        }
        collect(toolbar)
        return frames.sorted { $0.minX < $1.minX }
    }
}

@MainActor
private func value(of element: NSObject) -> String? {
    element.value(forKey: "accessibilityValue") as? String
}

@MainActor
private func menu(_ view: some View) -> NSMenu {
    let menu = NSHostingMenu(rootView: view)
    menu.update()
    return menu
}

/// What the shuffle menu of the toolbar has now. A menu stays as it was when it was made, so each
/// look at it needs a new one.
@MainActor
private func shuffleItems(_ model: AppModel) throws -> [NSMenuItem] {
    // As an item of another menu, it shows what it has.
    let shuffle = try #require(menu(ShuffleMenu(model: model)).items.first?.submenu)
    shuffle.update()
    // The first item has no title, because it stands for that of the menu. Separators have none.
    return shuffle.items.filter { !$0.title.isEmpty }
}

@MainActor
private func shuffleItem(_ title: String, _ model: AppModel) throws -> NSMenuItem {
    try #require(try shuffleItems(model).first { $0.title == title }, "\(title)")
}

/// The items below Balance by.
@MainActor
private func groupings(_ model: AppModel) throws -> [NSMenuItem] {
    let menu = try #require(try shuffleItem("Balance by", model).submenu)
    menu.update()
    return menu.items
}

@MainActor
private func checked(_ items: [NSMenuItem]) -> [String] {
    items.filter { $0.state == .on }.map(\.title)
}

private let strategies = ["Uniform", "Stratified", "Weighted", "Distributed", "Hierarchical"]

@MainActor
private func choose(_ item: NSMenuItem) throws {
    #expect(NSApplication.shared.sendAction(try #require(item.action), to: item.target, from: item))
}

extension WindowTests {
    @Test func theToolbarNamesTheShuffleInUseOnlyInRandomOrder() async throws {
        let browser = try await ShuffledBrowser(order: .filename)
        defer { browser.remove() }
        let model = browser.model
        let app = await HostedApp(model)
        defer { app.close() }
        #expect(try app.element("AXMenuButton", "Shuffle") == nil)
        #expect(try app.element("AXButton", "Reshuffle") == nil)
        await model.setFolderSortOrder(.random)
        await app.settle()
        #expect(value(of: try app.shuffleMenu()) == "Uniform")
        await model.applyShuffleSettings(ShuffleSettingsChange(settings: byKind, seed: .kept))
        await app.settle()
        #expect(value(of: try app.shuffleMenu()) == "Distributed by kind")
        await model.setFolderSortOrder(.captureDate)
        await app.settle()
        #expect(try app.element("AXMenuButton", "Shuffle") == nil)
        #expect(try app.element("AXButton", "Reshuffle") == nil)
    }

    @Test func theReshuffleButtonMakesAnotherOrder() async throws {
        let browser = try await ShuffledBrowser()
        defer { browser.remove() }
        let app = await HostedApp(browser.model)
        defer { app.close() }
        let before = browser.shown
        _ = try app.reshuffleButton().perform(NSSelectorFromString("accessibilityPerformPress"))
        await waitUntil { browser.shown != before }
        #expect(browser.shown.sorted() == before.sorted())
        #expect(browser.shown != before)
    }

    @Test func theShuffleMenuHasTheFiveStrategies() async throws {
        let browser = try await ShuffledBrowser(showsSubfolders: true)
        defer { browser.remove() }
        let model = browser.model
        #expect(try shuffleItems(model).map(\.title) == strategies + ["Balance by", "Shuffle Settings…"])
        #expect(try checked(shuffleItems(model)) == ["Uniform"])
        for title in strategies.reversed() {
            let requests = model.lastOrderRequest
            try choose(try shuffleItem(title, model))
            await waitUntil { ShuffleText.name(ShuffleStrategy(model.shuffleSettings.configuration)) == title }
            #expect(try checked(shuffleItems(model)) == [title])
            #expect(model.lastOrderRequest == requests + 1, "one choice makes one new order")
            #expect(try await browser.shown == browser.freshOrder(of: browser.trip, model.shuffleSettings))
            // Choosing it again keeps the check mark.
            try choose(try shuffleItem(title, model))
            #expect(try checked(shuffleItems(model)) == [title])
        }
        #expect(await browser.seedInUse == ShuffleSeed(rawValue: 500), "the seed stays")

        try choose(try shuffleItem("Shuffle Settings…", model))
        await waitUntil { model.shuffleSettingsSheet != nil }
        #expect(model.shuffleSettingsSheet?.draft.settings == model.shuffleSettings)
    }

    @Test(arguments: ShuffleGrouping.allCases)
    func eachStrategyInTheMenuSaysWhatOneSees(grouping: ShuffleGrouping) throws {
        let model = PreviewFixtures.makeShuffledModel()
        model.shuffleSettings = ShuffleSettings(configuration: .stratified(by: grouping))
        #expect(ShuffleStrategy.allCases.count == strategies.count)
        for strategy in ShuffleStrategy.allCases {
            let item = try shuffleItem(ShuffleText.name(strategy), model)
            #expect(item.toolTip == ShuffleText.explanation(strategy, by: grouping))
        }
    }

    @Test func balanceByHasWhatTheStrategyTreatsAsGroups() async throws {
        let browser = try await ShuffledBrowser(settings: try weightedSettings(), showsSubfolders: true)
        defer { browser.remove() }
        let model = browser.model
        #expect(try groupings(model).map(\.title) == [
            "Folder", "Top-Level Folder", "Capture Year", "Capture Month", "Capture Day", "Color Label", "Kind",
        ])
        #expect(try checked(groupings(model)) == ["Color Label"])
        let requests = model.lastOrderRequest
        try choose(try #require(try groupings(model).last))
        await waitUntil { model.lastOrderRequest > requests && model.pendingOrder == nil }
        #expect(model.lastOrderRequest == requests + 1)
        #expect(try checked(groupings(model)) == ["Kind"])
        #expect(model.shuffleSettings.configuration
            == .weighted(by: .kind, strength: try strength(0.3), runLimit: try runLimit(3)))
        #expect(await browser.seedInUse == ShuffleSeed(rawValue: 500))
    }

    @Test(arguments: [
        (ShuffleConfiguration.uniform, "Uniform treats all photos alike, without groups."),
        (.hierarchical(), "Hierarchical always follows the folder tree."),
    ])
    func balanceByIsGrayWithTheReasonWithoutAChoice(configuration: ShuffleConfiguration, reason: String) async throws {
        let model = PreviewFixtures.makeShuffledModel()
        #expect(try shuffleItem("Balance by", model).isEnabled)
        model.shuffleSettings = ShuffleSettings(configuration: configuration)
        let item = try shuffleItem("Balance by", model)
        #expect(!item.isEnabled)
        #expect(item.submenu == nil)
        #expect(item.toolTip == reason)
        // Nor does anything else choose it.
        await model.balanceShuffle(by: .kind)
        #expect(model.shuffleSettings.configuration == configuration)
        #expect(model.shuffleOptions.grouping == .folder)
    }

    /// While photos are sorted, no strategy has a check mark.
    @Test(arguments: [FolderSortOrder.random, .filename])
    func whatIsBalancedSaysWhichStrategyItUses(order: FolderSortOrder) throws {
        let model = PreviewFixtures.makeShuffledModel()
        model.folderSortOrder = order
        for (configuration, name) in [
            (ShuffleConfiguration.distributed(by: .folder), "Distributed"),
            (.weighted(by: .kind, strength: try strength(0.5)), "Weighted"),
        ] {
            model.shuffleSettings = ShuffleSettings(configuration: configuration)
            #expect(try groupings(model).map(\.toolTip)
                == ShuffleGrouping.allCases.map { _ in "Shuffles with \(name)" })
        }
    }

    /// The next choice starts from the strategy chosen last, so the item does too.
    @Test func balanceByFollowsAStrategyThatIsNotShownYet() async throws {
        let browser = try await ShuffledBrowser(showsSubfolders: true)
        defer { browser.remove() }
        let model = browser.model
        #expect(try !shuffleItem("Balance by", model).isEnabled)
        let weighting = try await browser.startHeld { await $0.chooseShuffleStrategy(.weighted) }
        #expect(try checked(shuffleItems(model)) == ["Uniform"], "what is shown")
        #expect(try checked(groupings(model)) == ["Folder"])
        browser.catalog.release()
        await weighting.value

        let leveling = try await browser.startHeld { await $0.chooseShuffleStrategy(.uniform) }
        #expect(try checked(shuffleItems(model)) == ["Weighted"])
        #expect(try !shuffleItem("Balance by", model).isEnabled)
        browser.catalog.release()
        await leveling.value
    }

    /// Sorted photos are shuffled at once by a choice in the View menu, so it says the same there.
    @Test(arguments: [FolderSortOrder.random, .filename])
    func theMenuSaysBeforeThatBalancingFoldersShowsSubfolders(order: FolderSortOrder) async throws {
        let note = "Balancing folders turns on Show Photos in Subfolders"
        let model = PreviewFixtures.makeShuffledModel()
        model.folderSortOrder = order
        #expect(try !shuffleItems(model).map(\.title).contains(note))
        model.showsSubfolders = false
        for configuration in [ShuffleConfiguration.stratified(by: .kind), .hierarchical()] {
            model.shuffleSettings = ShuffleSettings(configuration: configuration)
            #expect(try !shuffleItem(note, model).isEnabled, "it is only a text")
        }
        // Without groups, there is nothing to balance.
        model.shuffleSettings = .uniform
        #expect(try !shuffleItems(model).map(\.title).contains(note))
        // The rules of a smart collection say themselves whether subfolders count.
        model.shuffleSettings = ShuffleSettings(configuration: .stratified(by: .folder))
        model.selectedSource = .collection(1)
        try #require(!model.canShowSubfolders)
        #expect(try !shuffleItems(model).map(\.title).contains(note))
    }

    /// Also from Uniform, where the line about balancing isn't there.
    @Test(arguments: [
        (ShuffleGrouping.folder, ["Stratified", "Weighted", "Distributed", "Hierarchical"]),
        (.kind, ["Hierarchical"]),
    ])
    func aStrategyThatShowsSubfoldersSaysSoInItsTooltip(grouping: ShuffleGrouping, names: [String]) throws {
        let model = PreviewFixtures.makeShuffledModel()
        model.shuffleSettings = ShuffleSettings(configuration: .stratified(by: grouping))
        model.shuffleSettings = .uniform
        func saying() throws -> [String] {
            try shuffleItems(model).filter { $0.toolTip?.hasSuffix(" Turns on Show Photos in Subfolders.") == true }
                .map(\.title)
        }
        #expect(try saying() == [])
        model.showsSubfolders = false
        #expect(try saying() == names)
    }

    @Test func onlyTheViewMenuHasTheShuffleBesideTheSortOrders() throws {
        let model = PreviewFixtures.makeShuffledModel()
        let orders = ["Filename", "Capture Date", "Date Modified", "Date Added", "Random"]
        // As an item of another menu, it shows what it has.
        let toolbar = try #require(menu(FolderSortMenu(model: model)).items.first?.submenu)
        toolbar.update()
        #expect(toolbar.items.map(\.title) == orders)
        #expect(toolbar.items.filter { $0.state == .on }.map(\.title) == ["Random"])
        let view = menu(GridMenuItems(model: model))
        let sorting = try #require(view.items.first { $0.title == "Sort By" }?.submenu as? NSMenu)
        sorting.update()
        let titles = Set(sorting.items.map(\.title))
        #expect(titles.isSuperset(of: orders + strategies + ["Balance by", "Shuffle Settings…", "Reshuffle"]))
        #expect(checked(sorting.items) == ["Random", "Stratified"])
    }

    @Test func theShuffleCanNotBeChangedWhileThePhotosAreRead() async throws {
        let model = PreviewFixtures.makeShuffledModel()
        let app = await HostedApp(model)
        defer { app.close() }
        func enabled() throws -> [Bool?] {
            try [
                app.element("AXCheckBox", "Show Photos in Subfolders"), app.element("AXMenuButton", "Sort order"),
                app.shuffleMenu(), app.reshuffleButton(),
            ].map { $0?.value(forKey: "accessibilityEnabled") as? Bool }
        }
        #expect(try enabled() == [true, true, true, true])
        model.isUpdatingSort = true
        await app.settle()
        #expect(try enabled() == [false, false, false, false])

        // Nor in the View menu.
        let names = FolderSortOrder.allCases.map(FolderSortText.name) + strategies
            + ["Shuffle Settings…", "Reshuffle"]
        for isUpdating in [true, false] {
            model.isUpdatingSort = isUpdating
            let sorting = try #require(
                menu(GridMenuItems(model: model)).items.first { $0.title == "Sort By" }?.submenu)
            sorting.update()
            for name in names {
                let item = try #require(sorting.items.first { $0.title == name }, "\(name)")
                #expect(item.isEnabled == !isUpdating, "\(name)")
            }
        }
    }

    // MARK: - Keyboard and tooltips

    @Test(arguments: [HostedApp.narrowestPhotos, 900])
    func theKeyboardGoesThroughTheToolbarFromLeftToRight(width: CGFloat) async throws {
        let app = await HostedApp(PreviewFixtures.makeShuffledModel())
        defer { app.close() }
        try await app.resizePhotos(to: width)
        try await app.select("beach.jpg")
        let stops = try await app.keyboardStops()
        #expect(stops.map(\.name) == [
            "Show Photos in Subfolders", "Sort order", "Shuffle", "Reshuffle", "Rating for beach.jpg",
            "Color label for beach.jpg", "Thumbnail size",
        ])
        for stop in stops {
            #expect(app.window.makeFirstResponder(stop.view), "\(stop.name)")
            await app.settle()
            #expect(app.window.firstResponder === stop.view, "\(stop.name) keeps the keyboard")
        }
    }

    @Test func theSpaceBarPressesReshuffle() async throws {
        // SwiftUI presses buttons with a key only in the window in front.
        try PretendApplication.install()
        PretendApplication.isInFront = true
        defer { PretendApplication.isInFront = false }
        let browser = try await ShuffledBrowser()
        defer { browser.remove() }
        let app = await HostedApp(browser.model)
        defer { app.close() }
        app.window.isInFront = true
        let before = browser.shown
        let stops = try await app.keyboardStops()
        app.window.makeFirstResponder(try #require(stops.first { $0.name == "Reshuffle" }).view)
        await app.settle()
        try await app.press(.space)
        await waitUntil { browser.shown != before }
        #expect(browser.shown.sorted() == before.sorted())
        #expect(browser.shown != before)
    }

    /// Its frame is as far from the symbol as those of the menus are from their titles.
    @Test(.enabled("macOS draws no windows while the display sleeps") { PretendWindow.canBePictured })
    func reshuffleShowsTheKeyboardFocusLikeTheMenusBesideIt() async throws {
        try PretendApplication.install()
        PretendApplication.isInFront = true
        defer { PretendApplication.isInFront = false }
        let app = await HostedApp(PreviewFixtures.makeShuffledModel(), size: NSSize(width: 1_200, height: 700))
        defer { app.close() }
        app.window.isInFront = true
        let stops = try await app.keyboardStops()
        func frame(_ name: String) throws -> NSRect {
            let view = try #require(stops.first { $0.name == name }, "\(name)").view
            return view.convert(view.bounds, to: nil)
        }
        // Where only the left edge of the frame can be, before the symbol.
        var edges: [String: NSRect] = [:]
        for (name, start) in [("Sort order", 1.0), ("Shuffle", 1), ("Reshuffle", -3)] {
            let frame = try frame(name)
            edges[name] = NSRect(x: frame.minX + start, y: frame.midY - 3, width: 6, height: 6)
        }
        let names = edges.keys.sorted()
        app.window.makeFirstResponder(try app.grid())
        await app.settle()
        let before = try await app.window.picture(showing: names.map(frame))
        for name in names {
            #expect(before.contrast(in: try #require(edges[name])) < 1.2, "\(name): only its frame is there")
        }
        for name in names {
            let edge = try #require(edges[name])
            app.window.makeFirstResponder(try #require(stops.first { $0.name == name }).view)
            // The frame appears a moment later.
            var contrast = 1.0
            let deadline = SuspendingClock.now + hangLimit
            while contrast < 1.5, SuspendingClock.now < deadline {
                contrast = try await app.window.picture(showing: [try frame(name)]).contrast(in: edge)
            }
            #expect(contrast >= 1.5, "\(name)")
        }
    }

    /// Not every style of a button does that.
    @Test(.enabled("macOS draws no windows while the display sleeps") { PretendWindow.canBePictured })
    func reshuffleFadesLikeTheMenusWhileItCanNotBeUsed() async throws {
        let app = await HostedApp(PreviewFixtures.makeShuffledModel(), size: NSSize(width: 1_200, height: 700))
        defer { app.close() }
        app.window.isInFront = true
        let frames = try [app.shuffleMenu(), app.reshuffleButton()].map {
            app.window.convertFromScreen(try #require($0.value(forKey: "accessibilityFrame") as? NSRect))
        }
        let picture = try await app.window.picture(showing: frames)
        let before = frames.map(picture.contrast)
        app.model.isUpdatingSort = true
        await app.settle()
        var after = before
        let deadline = SuspendingClock.now + hangLimit
        func haveFaded() -> Bool { zip(before, after).allSatisfy { $1 < $0 / 2 } }
        while !haveFaded(), SuspendingClock.now < deadline {
            after = try await frames.map(app.window.picture(showing: frames).contrast)
        }
        #expect(haveFaded(), "the menu and the button: \(before), then \(after)")
    }

    @Test(arguments: [HostedApp.narrowestPhotos, 900])
    func eachControlHasATooltip(width: CGFloat) async throws {
        let app = await HostedApp(PreviewFixtures.makeShuffledModel())
        defer { app.close() }
        try await app.resizePhotos(to: width)
        try await app.select("beach.jpg")
        func tooltip(_ role: String, _ name: String) throws -> String? {
            let element = try #require(try app.element(role, name), "\(name)")
            let frame = app.window.convertFromScreen(
                try #require(element.value(forKey: "accessibilityFrame") as? NSRect))
            return try app.tooltip(at: NSPoint(x: frame.midX, y: frame.midY))
        }
        #expect(try tooltip("AXCheckBox", "Show Photos in Subfolders") == "Show Photos in Subfolders")
        #expect(try tooltip("AXMenuButton", "Sort order") == "Sort: Random")
        #expect(try tooltip("AXMenuButton", "Shuffle") == "Shuffle: Stratified by folder")
        #expect(try tooltip("AXButton", "Reshuffle") == "Reshuffle: show the photos in a new random order")
        #expect(try tooltip("AXMenuButton", "Color label for beach.jpg") == "Color label for beach.jpg")
        #expect(try tooltip("AXMenuButton", "Rating for beach.jpg") == "Rating for beach.jpg: No rating")
        #expect(try tooltip("AXSlider", "Thumbnail size") == "Thumbnail size")
    }

    // MARK: - Room

    /// Between the widest sidebar and the right panel, only the word "label" after a color has
    /// no room.
    @Test func theNarrowestWindowShowsTheWholeNameOfTheLabel() async throws {
        let app = await HostedApp(PreviewFixtures.makeShuffledModel())
        defer { app.close() }
        try await app.resizePhotos(to: HostedApp.narrowestPhotos)
        for (photo, title, spoken) in [
            ("clip.mkv", "Purple", "Purple label"), ("beach.jpg", "Red", "Red label"),
            ("missing.jpg", "No label", "No label"),
        ] {
            try await app.select(photo)
            #expect(try app.menuTitles().last == title)
            let label = try #require(try app.element("AXMenuButton", hasPrefix: "Color label for"))
            #expect(value(of: label) == spoken)
        }
    }

    /// In the narrowest place, on both sides of each limit in `GridToolbarRoom`, and in a wide
    /// window.
    @Test(arguments: [HostedApp.narrowestPhotos, 449, 450, 489, 490, 599, 600, 749, 750, 789, 790, 849, 850, 1_139])
    func nothingInTheToolbarOverlapsOrMovesTheLabel(width: CGFloat) async throws {
        let model = PreviewFixtures.makeShuffledModel()
        let app = await HostedApp(model)
        defer { app.close() }
        try await app.resizePhotos(to: width)
        let photos = try app.gridFrame()

        // Where the middle of the label was at first.
        var firstLabel: CGFloat?
        func check(_ state: String) throws {
            let frames = try app.toolbarFrames()
            #expect(try #require(frames.first).minX >= photos.minX + 8, "\(state)")
            #expect(try #require(frames.last).maxX <= photos.maxX - 8, "\(state)")
            for (one, next) in zip(frames, frames.dropFirst()) {
                #expect(one.maxX <= next.minX, "\(state): \(one) and \(next)")
            }
            let label = try #require(try app.element("AXMenuButton", hasPrefix: "Color label for"))
            let frame = app.window.convertFromScreen(
                try #require(label.value(forKey: "accessibilityFrame") as? NSRect))
            // Its title is as long as the label's name, so only its middle stays. The middle
            // can be off by a point after an update.
            let first = firstLabel ?? frame.midX
            firstLabel = first
            #expect(abs(frame.midX - first) <= 1, "\(state)")
        }
        func sliderFrame() throws -> NSRect? { try app.controls(["AXSlider"])["Thumbnail size"] }
        try await app.select("beach.jpg")
        let slider = try #require(try sliderFrame())
        for order in FolderSortOrder.allCases {
            for strategy in order == .random ? ShuffleStrategy.allCases : [.uniform] {
                model.folderSortOrder = order
                model.shuffleSettings = ShuffleOptions().settings(for: strategy)
                model.selectItem(model.selectedItemID)
                await app.settle()
                if order == .random {
                    _ = try (app.shuffleMenu(), app.reshuffleButton())
                }
                try check("\(order), \(strategy)")
                model.selectAllItems(activating: nil)
                await app.settle()
                try check("\(order), \(strategy), all selected")
                #expect(try app.texts().contains(SelectionText.count(model.selection.count, of: model.selection.count)))
                let place = try #require(try sliderFrame())
                #expect(abs(place.minX - slider.minX) <= 1 && abs(place.maxX - slider.maxX) <= 1)
                model.openLoupe()
                await app.settle()
                try check("\(order), \(strategy), Loupe view")
                model.closeLoupe()
                await app.settle()
            }
        }
    }

    /// Each limit in `GridToolbarRoom` from both sides.
    @Test func aNarrowWindowHasNoWordForSortAndThenNoNameOfTheStrategy() async throws {
        let model = PreviewFixtures.makeShuffledModel()
        let app = await HostedApp(model)
        defer { app.close() }
        for (width, titles) in [
            (900, ["Sort: Random", "Stratified", "No rating", "Red label"]),
            (850, ["Sort: Random", "Stratified", "No rating", "Red label"]),
            (849, ["Sort: Random", "Stratified", "", "Red label"]),
            (790, ["Sort: Random", "Stratified", "", "Red label"]),
            (789, ["Random", "Stratified", "", "Red label"]),
            (750, ["Random", "Stratified", "", "Red label"]),
            (749, ["Random", "", "", "Red label"]),
            (600, ["Random", "", "", "Red label"]),
            (599, ["Random", "", "", "Red"]),
            (490, ["Random", "", "", "Red"]),
            (489, ["", "", "", "Red"]),
            (HostedApp.narrowestPhotos, ["", "", "", "Red"]),
        ] as [(CGFloat, [String])] {
            try await app.resizePhotos(to: width)
            try await app.select("beach.jpg")
            #expect(try app.menuTitles() == titles, "\(width) points")
            #expect(value(of: try app.shuffleMenu()) == "Stratified by folder")
        }
        // Without the shuffle, there is room for the word longer.
        model.folderSortOrder = .captureDate
        for (width, titles) in [
            (600, ["Sort: Capture Date", "", "Red label"]),
            (599, ["Capture Date", "", "Red"]),
            (HostedApp.narrowestPhotos, ["Capture Date", "", "Red"]),
        ] as [(CGFloat, [String])] {
            try await app.resizePhotos(to: width)
            #expect(try app.menuTitles() == titles, "\(width) points")
        }
    }
}
#endif
