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
        let shuffle = menu(ShuffleMenuItems(model: model))
        #expect(shuffle.items.filter { !$0.isSeparatorItem }.map(\.title) == [
            "Shuffle Presets", "Uniform", "Balanced Folders", "Balanced Capture Years", "Hierarchical Folders", "Trips",
            "Favorites from Every Label", "Shuffle Settings…",
        ])
        #expect(shuffle.items.filter { $0.state == .on }.map(\.title) == ["Uniform"])

        try choose(try #require(shuffle.items.first { $0.title == "Trips" }))
        await waitUntil { model.shufflePresetInUse?.name == "Trips" }
        shuffle.update()
        #expect(shuffle.items.filter { $0.state == .on }.map(\.title) == ["Trips"])
        // Choosing it again keeps the check mark.
        try choose(try #require(shuffle.items.first { $0.title == "Trips" }))
        shuffle.update()
        #expect(shuffle.items.filter { $0.state == .on }.map(\.title) == ["Trips"])

        try choose(try #require(shuffle.items.last))
        await waitUntil { model.shuffleSettingsSheet != nil }
        #expect(model.shuffleSettingsSheet?.draft.settings == model.shuffleSettings)
    }

    @Test func onlyTheViewMenuHasTheShuffleBesideTheSortOrders() throws {
        let model = PreviewFixtures.makeShuffledModel()
        let orders = ["Filename", "Capture Date", "Date Added", "Random"]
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
    }

    /// Beside the widest sidebar, the grid has 420 points in the smallest window.
    @Test(arguments: [720.0, 860, 1_050, 1_200, 1_440])
    func nothingInTheToolbarOverlapsOrMovesTheLabel(width: Double) async throws {
        let model = PreviewFixtures.makeShuffledModel()
        var presets = PreviewFixtures.shufflePresets()
        try presets.save(custom, as: "Everything from the Last Ten Years, but Balanced by Kind and Spread Out")
        model.shufflePresets = presets
        let app = await HostedApp(model, size: NSSize(width: width, height: 600))
        defer { app.close() }
        try app.splitView().setPosition(1_000, ofDividerAt: 0)
        await app.settle()
        let photos = try app.gridFrame()

        var places: Set<[Int]> = []
        func check(_ state: String) throws {
            let frames = try app.toolbarFrames()
            #expect(try #require(frames.first).minX >= photos.minX + 8, "\(state)")
            #expect(try #require(frames.last).maxX <= photos.maxX - 8, "\(state)")
            for (one, next) in zip(frames, frames.dropFirst()) {
                #expect(one.maxX <= next.minX, "\(state): \(one) and \(next)")
            }
            // The label and the thumbnail size, or the zoom.
            let label = try #require(try app.element("AXMenuButton", hasPrefix: "Color label for"))
            let frame = app.window.convertFromScreen(
                try #require(label.value(forKey: "accessibilityFrame") as? NSRect))
            // Its title is as long as the label's name, so only its middle stays. The middle
            // can be off by a point after an update.
            places.insert([Int((frame.midX / 3).rounded())])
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
                #expect(try app.texts().contains(SelectionText.count(model.selection.count)))
                #expect(try sliderFrame() == slider)
                model.openLoupe()
                await app.settle()
                try check("\(order), \(model.shufflePresetInUse?.name ?? "-"), Loupe view")
                model.closeLoupe()
                await app.settle()
            }
        }
        #expect(places.count == 1, "\(places)")
    }

    @Test func aNarrowWindowHasNoWordForSortAndThenNoNameOfThePreset() async throws {
        let model = PreviewFixtures.makeShuffledModel()
        let app = await HostedApp(model, size: NSSize(width: 1_440, height: 600))
        defer { app.close() }
        func widths(_ width: Double) async throws -> (sort: CGFloat, shuffle: CGFloat) {
            await app.resize(to: NSSize(width: width, height: 600))
            func measure(_ name: String) throws -> CGFloat {
                let menu = try #require(try app.element("AXMenuButton", name), "\(name)")
                let frame = try #require(menu.value(forKey: "accessibilityFrame") as? NSRect)
                return frame.width
            }
            return (try measure("Sort order"), try measure("Shuffle"))
        }
        let wide = try await widths(1_440)
        let medium = try await widths(1_030)
        let narrow = try await widths(720)
        #expect(medium.sort < wide.sort - 20, "without the word")
        #expect(medium.shuffle == wide.shuffle, "still with the name")
        #expect(wide.shuffle > 120)
        #expect(narrow.sort == medium.sort)
        #expect(narrow.shuffle < 45, "only the symbol")
        #expect(value(of: try app.shuffleMenu()) == "Balanced Folders")
    }
}
#endif
