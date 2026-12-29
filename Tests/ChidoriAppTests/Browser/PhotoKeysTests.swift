// Scenarios: features/browsing/loupe-view.feature and features/browsing/selection.feature
//
// Keys without ⌘ that a menu item has too, pressed where the photos have the keyboard and no menu
// takes them. In the released app, E only made the error sound in the grid, while the tests asked a
// menu of their own.
#if DEBUG
import AppKit
import SwiftUI
import Testing
import ChidoriDomain
@testable import ChidoriApp

private let leftArrow = "\u{F702}", rightArrow = "\u{F703}"
private let homeKey = "\u{F729}", endKey = "\u{F72B}"

/// Where these keys are on the keyboard.
private let keyCodes: [String: UInt16] = [
    "e": 14, "g": 5, "z": 6, "/": 44, "\\": 42, "k": 40, homeKey: 115, endKey: 119, leftArrow: 123, rightArrow: 124,
    "\u{F709}": 97, "\u{F70A}": 98, "\u{F70B}": 100,
]

@MainActor
private func plainKey(
    _ key: String, _ modifiers: NSEvent.ModifierFlags = [], in window: NSWindow? = nil, isRepeat: Bool = false
) throws -> NSEvent {
    if let key = TypedKey(rawValue: key) {
        return try key.event(modifiers, in: window, isRepeat: isRepeat)
    }
    let code = try #require(keyCodes[key], "\(key) needs its key code")
    let typed = modifiers.contains(.capsLock) ? key.uppercased() : key
    return try #require(NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0,
        windowNumber: window?.windowNumber ?? 0, context: nil, characters: typed, charactersIgnoringModifiers: typed,
        isARepeat: isRepeat, keyCode: code))
}

@MainActor
private extension HostedApp {
    /// The window gives it to whatever has the keyboard, without asking a menu.
    func pressWithoutMenu(
        _ key: String, _ modifiers: NSEvent.ModifierFlags = [], isRepeat: Bool = false
    ) async throws {
        window.sendEvent(try plainKey(key, modifiers, in: window, isRepeat: isRepeat))
        await settle()
    }
}

@MainActor
private func openApp() async throws -> HostedApp {
    let app = await HostedApp(try makeLoupeModel(NumberedPhotoLoader()), size: NSSize(width: 1_200, height: 850))
    app.window.isInFront = true
    try await app.showNumberedPhotos(20)
    return app
}

extension WindowTests {
    @Test(arguments: [PhotoPlace.grid, .filmstrip], [false, true])
    func eAndGWorkWithoutTheMenu(place: PhotoPlace, hasCapsLock: Bool) async throws {
        let modifiers: NSEvent.ModifierFlags = hasCapsLock ? .capsLock : []
        let app = try await openApp()
        defer { app.close() }
        app.model.selectItem(10_003)
        await app.settle()
        try app.focusPhotos(in: place)
        try await app.pressWithoutMenu("e", modifiers)
        #expect(app.model.loupe != nil)
        #expect(app.model.selectedItemID == 10_003)
        try app.focusPhotos(in: place == .grid ? .loupe : .filmstrip)
        try await app.pressWithoutMenu("g", modifiers)
        #expect(app.model.loupe == nil)
        #expect(app.model.selectedItemID == 10_003)
    }

    @Test func zZoomsOnceWithoutTheMenu() async throws {
        let app = try await openApp()
        defer { app.close() }
        app.model.selectItem(10_003)
        app.model.openLoupe()
        await waitUntil { app.sharpNumber == 3 }
        try app.focusPhotos(in: .loupe)
        try await app.pressWithoutMenu("z")
        #expect(app.model.loupeLevel == .full)
        try await app.pressWithoutMenu("z", isRepeat: true)
        #expect(app.model.loupeLevel == .full, "holding it down would go back and forth")
        try await app.pressWithoutMenu("z")
        #expect(app.model.loupeLevel == .fit)
    }

    @Test func theOtherKeysOfTheMenusWorkWithoutThem() async throws {
        let app = try await openApp()
        defer { app.close() }
        let model = app.model
        model.selection = MediaSelection([10_003, 10_005], activeID: 10_003)
        await app.settle()
        try app.focusPhotos()
        try await app.pressWithoutMenu("/")
        #expect(model.selection.itemIDs == [10_005])
        try await app.pressWithoutMenu(endKey)
        #expect(model.selection.itemIDs == [10_020])
        try await app.pressWithoutMenu(homeKey)
        #expect(model.selection.itemIDs == [10_001])
        let showsBar = model.filtering.showsBar
        try await app.pressWithoutMenu("\\")
        #expect(model.filtering.showsBar != showsBar)
    }

    /// They are only for what has the keyboard.
    @Test func inTheFolderTreeTheseKeysDoNothingToThePhotos() async throws {
        let app = try await openApp()
        defer { app.close() }
        app.model.selectItem(10_003)
        await app.settle()
        try #require(app.window.makeFirstResponder(try app.folderTree()))
        try await app.pressWithoutMenu("e")
        #expect(app.model.loupe == nil)
        #expect(app.model.selectedItemID == 10_003)
    }
}

/// A new item with such a key fails here until the photos know the key too.
@MainActor
@Test(arguments: [false, true])
func thePhotosKnowTheKeysOfAllMenuItemsWithoutCommand(isLoupe: Bool) async throws {
    let (model, _) = try makeKeywordModel()
    try model.select(["beach.jpg"])
    func keys(_ menu: NSMenu) -> [(key: String, modifiers: NSEvent.ModifierFlags)] {
        menu.update()
        return menu.items.flatMap { item in
            item.submenu.map(keys) ?? (
                item.keyEquivalent.isEmpty || item.keyEquivalentModifierMask.contains(.command)
                    ? [] : [(item.keyEquivalent, item.keyEquivalentModifierMask)])
        }
    }
    let all = [
        NSHostingMenu(rootView: AnyView(SelectionMenuItems(model: model))),
        NSHostingMenu(rootView: AnyView(GridMenuItems(model: model))),
        NSHostingMenu(rootView: AnyView(PhotoMenuItems(model: model))),
        NSHostingMenu(rootView: AnyView(KeywordMenuItems(model: model))),
        NSHostingMenu(rootView: AnyView(LibraryMenuItems(model: model))),
    ].flatMap(keys)
    try #require(Set(["e", "g", "z", "/", "\\", "8", "x"]).isSubset(of: all.map(\.key)))
    var unknown: Set<String> = []
    for (key, modifiers) in all {
        // The grid moves with the arrow keys itself.
        if !isLoupe, [leftArrow, rightArrow].contains(key) { continue }
        isLoupe ? model.openLoupe() : model.closeLoupe()
        if !model.performPhotoKey(try plainKey(key, modifiers)) {
            unknown.insert(key)
        }
        await model.newestChange?.value
    }
    // Only the menu has these: F6 to F8 for the panels, and ⇧K, which changes keywords.
    #expect(unknown == ["\u{F709}", "\u{F70A}", "\u{F70B}", "k"])
}
#endif
