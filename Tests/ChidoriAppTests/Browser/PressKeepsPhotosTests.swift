// Covers system invariant S9 in docs/ARCHITECTURE.md where the mouse is involved: a press or an open menu is
// about the photos that were selected when it began. Boxes: KeywordPressTests.
// Scenarios: features/labeling/keywording-panel.feature, features/labeling/color-labels.feature
#if DEBUG
import AppKit
import SwiftUI
import Testing
import ChidoriDomain
@testable import ChidoriApp

private let photos = ["beach.jpg", "sunset.jpg", "forest.jpg", "harbor.jpg"]

/// Beach has Rome and Family, Harbor nothing, and the others have Family. Boats is the keyword used
/// last and the one for Shift-K.
@MainActor
private func makeModel() async throws -> AppModel {
    let (model, _) = try makeKeywordModel()
    try model.createKeywords("Boats")
    await model.readKeywordTree()
    let boats = try model.keywordID("Boats")
    model.recentKeywordIDs = [boats]
    model.chooseKeyword(.existing(boats))
    return model
}

@MainActor
private extension AppModel {
    /// Everything that a change of photos can change.
    func marks() throws -> [String] {
        let (labels, ratings) = (try savedLabels(), try savedRatings())
        return try photos.map { "\(try savedKeywords(of: [$0])[0]) \(labels[$0].map { "\($0)" } ?? "") \(ratings[$0].map { "\($0)" } ?? "")" }
    }

    /// Why the keywords weren't changed, whichever they were.
    var keywordReason: KeywordActionError? {
        if case .notChanged(_, _, let reason) = keywordError { reason } else { keywordError }
    }

    /// These, with the last one as the active photo.
    func selectSeries(_ names: [String]) throws {
        try select(names)
        selection = MediaSelection(selection.itemIDs, activeID: try itemID(try #require(names.last)))
    }

    /// What macOS says when the user opens a menu, which a test can't do.
    func open(_ menu: NSMenu, isMenuBar: Bool) {
        // It goes away again, or it would also hear of the menus of other tests.
        let delegate = LibraryAppDelegate()
        delegate.model = self
        delegate.menuBar = { isMenuBar ? menu : nil }
        NotificationCenter.default.post(name: NSMenu.didBeginTrackingNotification, object: menu)
    }
}

/// A button in the panel that changes the selected photos.
enum PhotoButtonInPanel: CaseIterable {
    case suggestion, plus, minus, recent, chosen

    var name: String {
        switch self {
        case .suggestion: "Boats"
        case .plus: "Add Family to All 2"
        case .minus: "Remove Family"
        case .recent: "Add Boats"
        case .chosen: "Add or Remove Boats"
        }
    }

    var selected: [String] { self == .plus ? ["harbor.jpg", "sunset.jpg"] : ["sunset.jpg"] }
    /// The button is there for these as well.
    var others: [String] { self == .plus ? ["harbor.jpg", "forest.jpg"] : ["beach.jpg"] }
    /// The buttons of Family are gone for this one.
    var withoutButton: [String] { self == .plus ? ["sunset.jpg"] : ["harbor.jpg"] }
}

enum MenuBelowPhotos: CaseIterable {
    case label, rating
}

enum DuringPress: CaseIterable {
    case nothing, otherPhotos, photosWithoutTheButton, noPhoto
}

@MainActor
private extension HostedApp {
    func buttonPoint(_ name: String) throws -> NSPoint {
        let button = try #require(try panelElements().first {
            $0.value(forKey: "accessibilityLabel") as? String == name
                && $0.value(forKey: "accessibilityRole") as? String == "AXButton"
        }, "\(name)")
        let frame = window.convertFromScreen(try #require(button.value(forKey: "accessibilityFrame") as? NSRect))
        return NSPoint(x: frame.midX, y: frame.midY)
    }

    func mouse(_ type: NSEvent.EventType, at point: NSPoint) async throws {
        window.sendEvent(try keywordMouseEvent(type, at: point))
        await settle()
    }

    /// Waits until the panel is about the selected photos.
    func showKeywords() async {
        await waitUntil { self.model.itemsForKeywords.isEmpty || self.model.shownKeywords != nil }
        await settle()
    }
}

@MainActor
private func openPanel(_ button: PhotoButtonInPanel) async throws -> HostedApp {
    let model = try await makeModel()
    model.showsRightPanel = true
    try model.select(button.selected)
    let app = await HostedApp(model, size: NSSize(width: 1_200, height: 900))
    await app.openForClicks()
    if button == .suggestion {
        model.typeKeywords("Boa")
    }
    await app.showKeywords()
    return app
}

extension WindowTests {
    @Test(arguments: PhotoButtonInPanel.allCases, DuringPress.allCases)
    func aPressOnAButtonIsOnlyForThePhotosSelectedWhenItBegan(button: PhotoButtonInPanel, event: DuringPress) async throws {
        for comesBack in [false, true] {
            let app = try await openPanel(button)
            defer { app.close() }
            let model = app.model
            let before = try model.marks()
            let point = try app.buttonPoint(button.name)
            try await app.mouse(.leftMouseDown, at: point)
            if comesBack { try await app.mouse(.leftMouseDragged, at: NSPoint(x: point.x, y: point.y - 60)) }
            switch event {
            case .nothing: break
            case .otherPhotos: try model.select(button.others)
            case .photosWithoutTheButton: try model.select(button.withoutButton)
            case .noPhoto: model.selectItem(nil)
            }
            await app.showKeywords()
            if comesBack { try await app.mouse(.leftMouseDragged, at: point) }
            #expect(try model.marks() == before, "nothing happens before I let go")
            try await app.mouse(.leftMouseUp, at: point)
            await model.newestChange?.value
            let after = try model.marks()
            let changed = photos.indices.filter { after[$0] != before[$0] }.map { photos[$0] }
            if event == .nothing {
                // Sunset has Family already.
                #expect(changed == (button == .plus ? ["harbor.jpg"] : ["sunset.jpg"]))
                #expect(model.keywordError == nil)
            } else {
                #expect(changed == [])
                #expect(model.keywordReason == .selectionChanged, "comes back: \(comesBack)")
            }
            // It names what wasn't changed, if the button is still where I let go. The plus button isn't: its
            // row goes and comes back.
            switch (button, event) {
            case (.suggestion, .otherPhotos): #expect(model.keywordError == .notAdded(["Boats"], .selectionChanged))
            case (.minus, .otherPhotos): #expect(model.keywordError == .notRemoved(["Family"], .selectionChanged))
            case (.recent, .photosWithoutTheButton):
                #expect(model.keywordError == .notAdded(["Boats"], .selectionChanged))
            default: break
            }
        }
    }

    /// A press that I gave up is over. The next one is about the photos of now, also without the mouse.
    @Test(arguments: [false, true])
    func aPressThatEndsBesideAButtonIsForgotten(usesMouse: Bool) async throws {
        let app = try await openPanel(.recent)
        defer { app.close() }
        let model = app.model
        let before = try model.marks()
        let point = try app.buttonPoint(PhotoButtonInPanel.recent.name)
        let beside = NSPoint(x: point.x, y: point.y - 60)
        try await app.mouse(.leftMouseDown, at: point)
        try await app.mouse(.leftMouseDragged, at: beside)
        try await app.mouse(.leftMouseUp, at: beside)
        try model.select(["harbor.jpg"])
        await app.showKeywords()
        #expect(try model.marks() == before && model.keywordError == nil)
        if usesMouse {
            try await app.mouse(.leftMouseDown, at: point)
            try await app.mouse(.leftMouseUp, at: point)
        } else {
            try app.pressPanelButton(PhotoButtonInPanel.recent.name)
        }
        await model.newestChange?.value
        #expect(try model.savedKeywords(of: photos) == [["Family", "Italy > Rome"], ["Family"], ["Family"], ["Boats"]])
        #expect(model.keywordError == nil)
    }

    /// The button is off for a moment, as after a refused change.
    @Test(arguments: [false, true], [false, true])
    func aPressWhileTheButtonGoesOffIsForgotten(comesBackBefore: Bool, usesMouse: Bool) async throws {
        let app = try await openPanel(.recent)
        defer { app.close() }
        let model = app.model
        let before = try model.marks()
        let point = try app.buttonPoint(PhotoButtonInPanel.recent.name)
        try await app.mouse(.leftMouseDown, at: point)
        model.refusedChanges.readCount += 1
        await app.settle()
        if comesBackBefore {
            model.refusedChanges.readCount -= 1
            try model.select(["harbor.jpg"])
            await app.showKeywords()
            try await app.mouse(.leftMouseDragged, at: NSPoint(x: point.x + 1, y: point.y))
        }
        try await app.mouse(.leftMouseUp, at: point)
        await model.newestChange?.value
        #expect(try model.marks() == before, "the first press")
        if !comesBackBefore {
            model.refusedChanges.readCount -= 1
            try model.select(["harbor.jpg"])
            await app.showKeywords()
        }
        #expect(model.keywordReason == (comesBackBefore ? .selectionChanged : .stillChanging))
        model.keywordError = nil

        if usesMouse {
            try await app.mouse(.leftMouseDown, at: point)
            try await app.mouse(.leftMouseUp, at: point)
        } else {
            try app.pressPanelButton(PhotoButtonInPanel.recent.name)
        }
        await model.newestChange?.value
        #expect(try model.savedKeywords(of: photos) == [["Family", "Italy > Rome"], ["Family"], ["Family"], ["Boats"]])
        #expect(model.keywordError == nil)
    }

    /// Other photos turn it off, such as one that can't get keywords, or another folder.
    @Test func aPressSaysSoIfOtherPhotosTurnedTheButtonOff() async throws {
        let app = try await openPanel(.recent)
        defer { app.close() }
        let model = app.model
        let point = try app.buttonPoint(PhotoButtonInPanel.recent.name)
        try await app.mouse(.leftMouseDown, at: point)
        model.refusedChanges.readCount += 1
        try model.select(["harbor.jpg"])
        await app.showKeywords()
        try await app.mouse(.leftMouseUp, at: point)
        await model.newestChange?.value
        #expect(model.keywordReason != nil)
        #expect(try model.savedKeywords(of: ["sunset.jpg", "harbor.jpg"]) == [["Family"], []])
        await app.settle()
        let button = try #require(try app.panelElements().first {
            $0.value(forKey: "accessibilityLabel") as? String == PhotoButtonInPanel.recent.name
        })
        #expect(button.value(forKey: "accessibilityEnabled") as? Bool == false, "it is off once I let go")
    }

    /// So fast that nothing else ran between the two.
    @Test(arguments: [false, true])
    func aPressRightAfterAnotherIsForThePhotosSelectedWhenItBegan(changesSelection: Bool) async throws {
        let app = try await openPanel(.recent)
        defer { app.close() }
        let model = app.model
        let before = try model.marks()
        let point = try app.buttonPoint(PhotoButtonInPanel.recent.name)
        let beside = NSPoint(x: point.x, y: point.y - 60)
        for (type, place) in [(NSEvent.EventType.leftMouseDown, point), (.leftMouseDragged, beside), (.leftMouseUp, beside)] {
            app.window.sendEvent(try app.keywordMouseEvent(type, at: place))
        }
        try model.select(["harbor.jpg"])
        app.window.sendEvent(try app.keywordMouseEvent(.leftMouseDown, at: point))
        await app.showKeywords()
        model.keywordError = nil
        if changesSelection {
            try model.select(["sunset.jpg"])
            await app.showKeywords()
        }
        try await app.mouse(.leftMouseUp, at: point)
        await model.newestChange?.value
        #expect(try model.marks()[0...2] == before[0...2])
        #expect(try model.savedKeywords(of: ["harbor.jpg"]) == [changesSelection ? [] : ["Boats"]])
        #expect(model.keywordReason == (changesSelection ? .selectionChanged : nil))
    }

    @Test(arguments: MenuBelowPhotos.allCases, [false, true])
    func aMenuBelowThePhotosIsOnlyForThoseSelectedWhenItOpened(
        kind: MenuBelowPhotos, changesSelection: Bool
    ) async throws {
        _ = NSApplication.shared
        let model = try await makeModel()
        try model.select(["sunset.jpg"])
        // SwiftUI fills the real one only when it opens, so this makes a menu of the same view.
        let bar = switch kind {
        case .label: NSHostingMenu(rootView: AnyView(PhotoLabelButton(model: model, isShort: false)))
        case .rating: NSHostingMenu(rootView: AnyView(PhotoRatingButton(model: model, isShort: false)))
        }
        bar.update()
        let menu = try #require(bar.items.first?.submenu)
        model.open(menu, isMenuBar: false)
        menu.update()
        if changesSelection {
            try model.select(["beach.jpg"])
            await waitUntilMainThreadIsIdle()
            menu.update()
        }
        let (labels, ratings) = (try model.savedLabels(), try model.savedRatings())
        let title = kind == .label ? "Purple label" : "Rejected"
        let item = try #require(menu.items.first { $0.title == title }, "\(menu.items.map(\.title))")
        #expect(NSApplication.shared.sendAction(try #require(item.action), to: item.target, from: item))
        withExtendedLifetime(bar) {}
        await model.newestChange?.value
        let (isLabeled, isRated) = (kind == .label && !changesSelection, kind == .rating && !changesSelection)
        #expect(try model.savedLabels() == (isLabeled ? labels.merging(["sunset.jpg": .purple]) { $1 } : labels))
        #expect(try model.savedRatings() == (isRated ? ratings.merging(["sunset.jpg": .rejected]) { $1 } : ratings))
        #expect(model.labelError == (kind == .label && changesSelection ? .itemMoved : nil))
        #expect(model.ratingError == (kind == .rating && changesSelection ? .itemMoved : nil))
    }

    /// Nobody opened a menu for a key, so it never matters what one was about before.
    @Test func aKeyOfTheMenuBarIsForThePhotosOfNow() async throws {
        let app = try await openPanel(.recent)
        defer { app.close() }
        let model = app.model
        model.open(NSMenu(), isMenuBar: true)
        try model.select(["harbor.jpg"])
        await app.showKeywords()
        app.window.makeFirstResponder(try app.grid())
        try app.pressAnywhere("1", .option)
        await model.newestChange?.value
        #expect(try model.savedKeywords(of: ["harbor.jpg", "sunset.jpg"]) == [["Boats"], ["Family"]])
        try app.pressAnywhere("K", .shift)
        await model.newestChange?.value
        #expect(try model.savedKeywords(of: ["harbor.jpg", "sunset.jpg"]) == [[], ["Family"]])
        #expect(model.keywordError == nil)
    }
}

/// An item of the menu bar that changes the selected photos.
enum PhotoItemInMenuBar: CaseIterable {
    case label, rating, recent, chosen, ofActive

    @MainActor
    func menu(_ model: AppModel) -> NSMenu {
        switch self {
        case .label, .rating: NSHostingMenu(rootView: PhotoMenuItems(model: model))
        case .recent, .chosen, .ofActive: NSHostingMenu(rootView: KeywordMenuItems(model: model))
        }
    }

    /// Chooses it as the mouse does.
    @MainActor
    func choose(in menu: NSMenu) throws {
        func item(_ prefix: String, _ menu: NSMenu) throws -> NSMenuItem {
            try #require(menu.items.first { $0.title.hasPrefix(prefix) }, "\(prefix) in \(menu.items.map(\.title))")
        }
        let chosen = switch self {
        case .label: try item("Purple label", try #require(try item("Color Label", menu).submenu))
        case .rating: try item("Rejected", try #require(try item("Rating", menu).submenu))
        case .recent: try item("Boats", menu)
        case .chosen: try item("Add or Remove “Boats”", menu)
        case .ofActive: try item("Add Keywords of Active Photo", menu)
        }
        #expect(NSApplication.shared.sendAction(try #require(chosen.action), to: chosen.target, from: chosen))
    }
}

enum WhileMenuIsOpen: CaseIterable {
    case nothing, otherPhotos
    /// SwiftUI has worked out the items for the other photos by the time of the choice.
    case otherPhotosAndMenuKnows
}

@MainActor
@Test(arguments: PhotoItemInMenuBar.allCases, WhileMenuIsOpen.allCases)
func anItemOfTheMenuBarIsOnlyForThePhotosSelectedWhenItOpened(item: PhotoItemInMenuBar, event: WhileMenuIsOpen) async throws {
    _ = NSApplication.shared
    let model = try await makeModel()
    model.seePhotos()
    try model.selectSeries(["sunset.jpg", "beach.jpg"])
    let menu = item.menu(model)
    model.open(menu, isMenuBar: true)
    await waitUntilMainThreadIsIdle()
    func update() {
        menu.update()
        menu.items.forEach { $0.submenu?.update() }
    }
    update()
    if event != .nothing { try model.selectSeries(["forest.jpg", "beach.jpg"]) }
    if event == .otherPhotosAndMenuKnows {
        await waitUntilMainThreadIsIdle()
        update()
    }
    let before = try model.marks()
    try item.choose(in: menu)
    withExtendedLifetime(menu) {}
    await model.newestChange?.value
    let after = try model.marks()
    let changed = photos.indices.filter { after[$0] != before[$0] }.map { photos[$0] }
    guard event != .nothing else {
        // Beach has all keywords of the active photo, because it is that one.
        #expect(changed == (item == .ofActive ? ["sunset.jpg"] : ["beach.jpg", "sunset.jpg"]))
        #expect(model.labelError == nil && model.ratingError == nil && model.keywordError == nil)
        return
    }
    #expect(changed == [])
    switch item {
    case .label: #expect(model.labelError == .itemsMoved)
    case .rating: #expect(model.ratingError == .itemsMoved)
    case .recent, .chosen: #expect(model.keywordReason == .selectionChanged)
    case .ofActive: #expect(model.keywordReason == .itemsMoved)
    }
}
#endif
