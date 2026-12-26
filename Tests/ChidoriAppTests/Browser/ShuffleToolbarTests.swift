// Scenarios: features/browsing/grid-toolbar.feature
#if DEBUG
import AppKit
import SwiftUI
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

private let custom = ShuffleSettings(configuration: .distributed(by: .kind))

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
            guard element.responds(to: Selector(("accessibilityRole"))) else { return }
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
        await model.applyShuffleSettings(ShuffleSettingsChange(settings: custom, seed: .kept))
        await app.settle()
        #expect(value(of: try app.shuffleMenu()) == "Custom")
        var presets = model.shufflePresets
        try presets.save(custom, as: "Trips")
        model.saveShufflePresets(presets)
        await app.settle()
        #expect(value(of: try app.shuffleMenu()) == "Trips")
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
        _ = try app.reshuffleButton().perform(Selector(("accessibilityPerformPress")))
        await waitUntil { browser.shown != before }
        #expect(browser.shown.sorted() == before.sorted())
        #expect(browser.shown != before)
    }

    @Test func theShuffleMenuHasAllPresetsAndTheSettings() async throws {
        let browser = try await ShuffledBrowser()
        defer { browser.remove() }
        let model = browser.model
        model.saveShufflePresets(PreviewFixtures.shufflePresets())
        // As an item of another menu, the toolbar's menu shows what it has. It stays as it
        // was then, so each look at it makes a new one.
        func shuffle() throws -> NSMenu {
            let shuffle = try #require(menu(ShuffleMenu(model: model, nameWidth: nil)).items.first?.submenu)
            shuffle.update()
            return shuffle
        }
        func checked() throws -> [String] {
            try shuffle().items.filter { $0.state == .on }.map(\.title)
        }
        // The first item has no title, because it stands for that of the menu.
        #expect(try shuffle().items.map(\.title).filter { !$0.isEmpty } == [
            "Shuffle Presets", "Uniform", "Balanced Folders", "Balanced Capture Years", "Hierarchical Folders", "Trips",
            "Favorites from Every Label", "Shuffle Settings…",
        ])
        #expect(try checked() == ["Uniform"])

        try choose(try #require(try shuffle().items.first { $0.title == "Trips" }))
        await waitUntil { model.shufflePresetInUse?.name == "Trips" }
        #expect(try checked() == ["Trips"])
        // Choosing it again keeps the check mark.
        try choose(try #require(try shuffle().items.first { $0.title == "Trips" }))
        #expect(try checked() == ["Trips"])

        try choose(try #require(try shuffle().items.last))
        await waitUntil { model.shuffleSettingsSheet != nil }
        #expect(model.shuffleSettingsSheet?.draft.settings == model.shuffleSettings)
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
        #expect(titles.isSuperset(of: orders + [
            "Uniform", "Balanced Folders", "Balanced Capture Years", "Hierarchical Folders",
            "Shuffle Settings…", "Reshuffle",
        ]))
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
        let names = FolderSortOrder.allCases.map(FolderSortText.name) + model.shufflePresets.all.map(\.name)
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
            "Show Photos in Subfolders", "Sort order", "Shuffle", "Reshuffle", "Color label for beach.jpg",
            "Thumbnail size",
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
        #expect(try tooltip("AXMenuButton", "Shuffle") == "Shuffle: Balanced Folders")
        #expect(try tooltip("AXButton", "Reshuffle") == "Reshuffle: show the photos in a new random order")
        #expect(try tooltip("AXMenuButton", "Color label for beach.jpg") == "Color label for beach.jpg")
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
    @Test(arguments: [HostedApp.narrowestPhotos, 519, 520, 749, 750, 799, 800, 1_139])
    func nothingInTheToolbarOverlapsOrMovesTheLabel(width: CGFloat) async throws {
        let model = PreviewFixtures.makeShuffledModel()
        var presets = PreviewFixtures.shufflePresets()
        try presets.save(custom, as: "Everything from the Last Ten Years, but Balanced by Kind and Spread Out")
        model.shufflePresets = presets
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
            for settings in order == .random ? presets.all.map(\.settings) + [ShuffleSettings(
                configuration: .stratified(by: .captureDay))] : [.uniform] {
                model.folderSortOrder = order
                model.shuffleSettings = settings
                model.selectItem(model.selectedItemID)
                await app.settle()
                if order == .random {
                    _ = try (app.shuffleMenu(), app.reshuffleButton())
                }
                try check("\(order), \(model.shufflePresetInUse?.name ?? "-")")
                model.selectAllItems(activating: nil)
                await app.settle()
                try check("\(order), \(model.shufflePresetInUse?.name ?? "-"), all selected")
                #expect(try app.texts().contains(SelectionText.count(model.selection.count, of: model.selection.count)))
                let place = try #require(try sliderFrame())
                #expect(abs(place.minX - slider.minX) <= 1 && abs(place.maxX - slider.maxX) <= 1)
                model.openLoupe()
                await app.settle()
                try check("\(order), \(model.shufflePresetInUse?.name ?? "-"), Loupe view")
                model.closeLoupe()
                await app.settle()
            }
        }
    }

    /// Each limit in `GridToolbarRoom` from both sides.
    @Test func aNarrowWindowHasNoWordForSortAndThenNoNameOfThePreset() async throws {
        let model = PreviewFixtures.makeShuffledModel()
        let app = await HostedApp(model)
        defer { app.close() }
        for (width, titles) in [
            (900, ["Sort: Random", "Balanced Folders", "Red label"]),
            (800, ["Sort: Random", "Balanced Folders", "Red label"]),
            (799, ["Random", "Balanced Folders", "Red label"]),
            (750, ["Random", "Balanced Folders", "Red label"]),
            (749, ["Random", "", "Red label"]),
            (520, ["Random", "", "Red label"]),
            (519, ["Random", "", "Red"]),
            (HostedApp.narrowestPhotos, ["Random", "", "Red"]),
        ] as [(CGFloat, [String])] {
            try await app.resizePhotos(to: width)
            try await app.select("beach.jpg")
            #expect(try app.menuTitles() == titles, "\(width) points")
            #expect(value(of: try app.shuffleMenu()) == "Balanced Folders")
        }
        // Without the shuffle, there is room for the word longer.
        model.folderSortOrder = .captureDate
        for (width, titles) in [
            (520, ["Sort: Capture Date", "Red label"]),
            (519, ["Capture Date", "Red"]),
            (HostedApp.narrowestPhotos, ["Capture Date", "Red"]),
        ] as [(CGFloat, [String])] {
            try await app.resizePhotos(to: width)
            #expect(try app.menuTitles() == titles, "\(width) points")
        }
    }
}
#endif
