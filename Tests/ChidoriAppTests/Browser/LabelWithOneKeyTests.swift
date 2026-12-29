// Scenarios: features/labeling/label-with-one-key.feature
#if DEBUG
import AppKit
import SwiftUI
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

private let names = (0..<12).map { String(format: "%02d.jpg", $0) }

private let keys: [(TypedKey, ChidoriDomain.Label?)] = [
    (.six, .red), (.seven, .yellow), (.eight, .green), (.nine, .blue), (.p, .purple), (.u, nil),
]

private let stillChanging = "An earlier change to the photos wasn't finished yet, so no color label changed. Try again."

@MainActor
private func openApp() async throws -> HostedApp {
    let app = await HostedApp(try makeLoupeModel(NumberedPhotoLoader()), size: NSSize(width: 1_200, height: 850))
    app.window.isInFront = true
    return app
}

@MainActor
private extension AppModel {
    /// The key as the grid gets it if no menu took it.
    func press(_ key: TypedKey, _ modifiers: NSEvent.ModifierFlags = []) async throws {
        #expect(performPhotoKey(try key.event(modifiers)), "\(key), \(modifiers.rawValue)")
        await newestChange?.value
    }
}

// MARK: - The keys

@MainActor
@Test(arguments: keys)
func everyKeyGivesItsLabel(key: TypedKey, label: ChidoriDomain.Label?) async throws {
    let (model, _) = try makeKeywordModel()
    for (modifiers, goesOn) in [
        ([], false), (.shift, true), (.capsLock, false), ([.capsLock, .shift], true), (.numericPad, false),
    ] as [(NSEvent.ModifierFlags, Bool)] {
        try model.select(["beach.jpg"])
        // Another one than the key gives.
        await model.setSelectedItemLabel(label == .red ? .blue : .red)
        try await model.press(key, modifiers)
        #expect(try model.savedLabels()["beach.jpg"] == label, "\(modifiers.rawValue)")
        #expect(model.selectedItem?.displayName == (goesOn ? "clip.mkv" : "beach.jpg"), "\(modifiers.rawValue)")
    }
    for modifiers in [NSEvent.ModifierFlags.command, .option, .control, [.command, .shift]] {
        #expect(!model.performPhotoKey(try key.event(modifiers)), "\(modifiers.rawValue)")
    }
}

extension WindowTests {
    @Test(arguments: [(.grid, .eight, .green), (.filmstrip, .p, .purple), (.grid, .u, nil)]
        as [(PhotoPlace, TypedKey, ChidoriDomain.Label?)])
    func oneKeyLabelsAllSelectedPhotos(place: PhotoPlace, key: TypedKey, label: ChidoriDomain.Label?) async throws {
        let app = try await openApp()
        defer { app.close() }
        let model = app.model
        let before = try model.savedLabels()
        let selected = ["beach.jpg", "sunset.jpg", "clip.mkv"]
        try #require(Set(selected.map { before[$0] }).count > 1, "their labels differ")
        try model.select(selected)
        await app.settle()
        try app.focusPhotos(in: place)
        try app.press(key)
        await model.newestChange?.value
        var expected = before
        for name in selected { expected[name] = label }
        #expect(try model.savedLabels() == expected)
        #expect(model.folderContents?.items.filter { selected.contains($0.displayName) }.allSatisfy { $0.colorLabel == label } == true)
        #expect(model.selection.count == 3)
        await model.takeBack(.undo).value
        #expect(try model.savedLabels() == before)
        await model.takeBack(.redo).value
        #expect(try model.savedLabels() == expected)
    }

    @Test func inLoupeViewALabelKeyIsOnlyAboutThePhotoShown() async throws {
        let app = try await openApp()
        defer { app.close() }
        let model = app.model
        var expected = try model.savedLabels()
        try model.select(["beach.jpg", "sunset.jpg", "harbor.jpg"])
        model.openLoupe()
        await app.settle()
        try app.focusPhotos(in: .loupe)
        try app.press(.eight)
        await model.newestChange?.value
        expected[try #require(model.selectedItem).displayName] = .green
        #expect(try model.savedLabels() == expected)
        #expect(model.selection.count == 3)
    }

    /// As quickly as I like: none waits until the one before is saved.
    @Test(arguments: [(.grid, .eight, .green), (.loupe, .p, .purple), (.filmstrip, .u, nil)]
        as [(PhotoPlace, TypedKey, ChidoriDomain.Label?)])
    func withShiftTheNextPhotoFollowsALabel(place: PhotoPlace, key: TypedKey, label: ChidoriDomain.Label?) async throws {
        let app = try await openApp()
        defer { app.close() }
        let model = app.model
        var expected = try model.savedLabels()
        try await app.select("beach.jpg")
        if place == .loupe {
            model.openLoupe()
            await app.settle()
        }
        try app.focusPhotos(in: place)
        for _ in 1...3 { try app.press(key, .shift) }
        await model.newestChange?.value
        let order = try #require(model.folderContents).items.map(\.displayName)
        let start = try #require(order.firstIndex(of: "beach.jpg"))
        for name in order[start..<start + 3] { expected[name] = label }
        #expect(try model.savedLabels() == expected)
        #expect(model.selectedItem?.displayName == order[start + 3])
        #expect(model.selection.count == 1)
        #expect(model.labelError == nil)
    }

    @Test func holdingALabelKeyDownLabelsOnce() async throws {
        let app = try await openApp()
        defer { app.close() }
        var expected = try app.model.savedLabels()
        try await app.select("beach.jpg")
        try app.focusPhotos()
        try app.press(.eight, .shift)
        for _ in 1...3 { try app.press(.eight, .shift, isRepeat: true) }
        await app.model.newestChange?.value
        expected["beach.jpg"] = .green
        #expect(try app.model.savedLabels() == expected)
        #expect(app.model.selectedItem?.displayName == "clip.mkv")
    }

    @Test func whileITypeTheLabelKeysAreText() async throws {
        let app = try await openApp()
        defer { app.close() }
        let model = app.model
        let before = try model.savedLabels()
        try await app.select("beach.jpg")
        model.goToKeywordField()
        await waitUntil { app.isInKeywordField }
        for key in [TypedKey.p, .u, .eight] { try app.press(key) }
        for key in [TypedKey.p, .nine] { try app.press(key, .shift) }
        await model.newestChange?.value
        #expect(model.keywordEntry.text == "pu8P(")
        #expect(try model.savedLabels() == before)
        #expect(model.selectedItem?.displayName == "beach.jpg")
    }

    /// A folder has a label too, but the keys are about photos only.
    @Test func theLabelKeysDoNothingElsewhere() async throws {
        let app = try await openApp()
        defer { app.close() }
        let model = app.model
        let before = try model.savedLabels()
        let folders = model.folderRows.map(\.folder.colorLabel)
        try await app.select("beach.jpg")
        let tree = try #require(app.views(NSOutlineView.self).first { $0.accessibilityLabel() == "Folders" })
        try #require(app.window.makeFirstResponder(tree))
        // The settings, or a sheet.
        let other = PretendWindow(
            contentRect: NSRect(x: 0, y: 0, width: 300, height: 100), styleMask: .titled, backing: .buffered, defer: false)
        other.isReleasedWhenClosed = false
        defer { other.close() }
        for window in [app.window, other] {
            for (key, _) in keys {
                try app.press(key, in: window)
                try app.press(key, .shift, in: window)
            }
        }
        await model.newestChange?.value
        #expect(try model.savedLabels() == before)
        #expect(model.folderRows.map(\.folder.colorLabel) == folders)
        #expect(model.selectedItem?.displayName == "beach.jpg")
        #expect(model.labelError == nil)
    }

    /// The photos can't be seen then, and a gray item would still take the key.
    @Test func withoutTheWindowTheKeysLabelNothing() async throws {
        let app = try await openApp()
        let model = app.model
        let before = try model.savedLabels()
        try await app.select("beach.jpg")
        let menu = NSHostingMenu(rootView: PhotoMenuItems(model: model))
        func menuTakes(_ key: TypedKey, _ modifiers: NSEvent.ModifierFlags = []) throws -> Bool {
            menu.update()
            return menu.performKeyEquivalent(with: try key.event(modifiers))
        }
        app.closeForGood()
        await app.settle()
        for (key, _) in keys {
            #expect(try !menuTakes(key) && !menuTakes(key, .shift), "\(key) belongs to whatever has the keyboard")
        }
        #expect(grayItems(menu)["Color Label"] != nil)
        await model.newestChange?.value
        #expect(try model.savedLabels() == before)
        #expect(model.selectedItem?.displayName == "beach.jpg")

        let next = await HostedApp(model)
        defer { next.closeForGood() }
        await next.settle()
        #expect(try menuTakes(.eight))
        await model.newestChange?.value
        #expect(try model.savedLabels()["beach.jpg"] == .green)
    }

    /// macOS's current event can be from this window, such as the last click in it, while another
    /// library goes on to its next photo. Two tests that ran at the same time did that to each other.
    @Test func theNextPhotoFollowsOnlyWhereTheKeyWasPressed() async throws {
        let app = try await openApp()
        defer { app.close() }
        try await app.select("beach.jpg")
        try app.focusPhotos()
        let (other, _) = try makeKeywordModel()
        for key in [TypedKey.eight, .three] {
            try other.select(["beach.jpg"])
            NSApplication.shared.setValue(
                try app.keywordMouseEvent(.leftMouseUp, at: .zero), forKey: "currentEvent")
            defer { NSApplication.shared.setValue(nil, forKey: "currentEvent") }
            try #require(NSApplication.shared.currentEvent?.window?.firstResponder === (try app.grid()))
            #expect(other.performPhotoKey(try key.event(.shift)))
            #expect(other.selectedItem?.displayName == "clip.mkv", "\(key)")
            #expect(app.model.selectedItem?.displayName == "beach.jpg", "\(key)")
        }
        await other.newestChange?.value
    }
}

// MARK: - What changes and what doesn't

@MainActor
@Test func theSameLabelKeyAgainChangesNothing() async throws {
    let (model, _) = try makeKeywordModel()
    try model.select(["beach.jpg"])
    try await model.press(.eight)
    #expect(model.undoReport == nil)
    try await model.press(.eight)
    #expect(try model.savedLabels()["beach.jpg"] == .green)
    #expect(model.undoReport?.text == "Nothing changed, because it already has a green label.")
    #expect(model.undoMenu.undo == "Set Green Label")
}

@MainActor
@Test func aLabelAndARatingStayWhenTheOtherIsRemoved() async throws {
    let (model, _) = try makeKeywordModel()
    try model.removeRatings()
    try model.select(["beach.jpg"])
    for key in [TypedKey.nine, .four, .u] { try await model.press(key) }
    #expect(try model.savedLabels()["beach.jpg"] == nil)
    #expect(try model.savedRatings() == ["beach.jpg": .stars(.four)])
    for key in [TypedKey.nine, .zero] { try await model.press(key) }
    #expect(try model.savedLabels()["beach.jpg"] == .blue)
    #expect(try model.savedRatings().isEmpty)
}

@MainActor
@Test func withoutASelectedPhotoALabelKeySaysSo() async throws {
    let (model, _) = try makeKeywordModel()
    let before = try model.savedLabels()
    model.selectItem(nil)
    try await model.press(.six, .shift)
    #expect(model.labelError?.userMessage == "Select a photo or video first.")
    #expect(model.selection.isEmpty)
    #expect(try model.savedLabels() == before)
    try model.select(["beach.jpg"])
    try await model.press(.six)
    #expect(model.labelError == nil)
}

@MainActor
@Test func aKeyForManyPhotosAsksAndGoesOnOnlyThen() async throws {
    let folder = try await LargeFolder(names: names)
    defer { folder.remove() }
    let model = folder.model
    let ids = try #require(model.folderContents?.snapshot.itemIDs)
    model.selectItem(ids[0])
    model.extendSelection(to: ids[7])
    try await model.press(.eight, .shift)
    let question = try #require(model.labelToConfirm)
    #expect(question.title(.colors) == "Set the color label Green for 8 photos and videos?")
    #expect(try model.savedLabels(ids).allSatisfy { $0 == nil })
    #expect(model.selection.count == 8, "it goes on only once I confirm")
    // A key pressed right before the question opened doesn't change what its button does.
    try await model.press(.six)
    #expect(model.labelToConfirm?.label == .green)
    model.labelToConfirm = nil

    await model.confirmLabel(question)
    #expect(try model.savedLabels(ids) == ids.indices.map { $0 < 8 ? .green : nil })
    #expect(model.selection.count == 1)

    // Without Shift, they stay selected.
    model.selectItem(ids[0])
    model.extendSelection(to: ids[7])
    try await model.press(.u)
    await model.confirmLabel(try #require(model.labelToConfirm))
    #expect(try model.savedLabels(ids).allSatisfy { $0 == nil })
    #expect(model.selection.count == 8)
}

@MainActor
@Test func aLabelStaysWithThePhotoThatWasSelectedWhenIPressedTheKey() async throws {
    let folder = try await LargeFolder(names: names)
    defer { folder.remove() }
    let model = folder.model
    let ids = try #require(model.folderContents?.snapshot.itemIDs)
    model.selectItem(ids[6])
    try #require(model.selectedItem == nil, "its details aren't there yet")
    #expect(model.performPhotoKey(try TypedKey.nine.event(.shift)))
    #expect(model.selectedItemID == ids[7])
    await model.newestChange?.value
    #expect(model.labelError == nil && model.labelToConfirm == nil)
    #expect(try model.savedLabels(ids) == ids.indices.map { $0 == 6 ? .blue : nil })
}

/// The first photo isn't the same anymore, and I am at the third by the time that is known.
@MainActor
@Test func aRefusedLabelIsToldAlsoIfILabeledOthersMeanwhile() async throws {
    let folder = try await LargeFolder(names: names)
    defer { folder.remove() }
    let model = folder.model
    let ids = try #require(model.folderContents?.snapshot.itemIDs)
    model.selectItem(ids[0])
    folder.fileSystem.setListing(
        names.map { LargeFolder.file($0, modifiedAt: $0 == names[0] ? 9_000 : 1_000) }, at: LargeFolder.photosPath)
    _ = try await folder.environment.indexer.rescanFolder(folder.photos.id, policy: .folderOpen)
    for _ in 1...2 { #expect(model.performPhotoKey(try TypedKey.eight.event(.shift))) }
    await model.newestChange?.value
    #expect(model.labelError == .itemMoved)
    #expect(try model.savedLabels(ids) == ids.indices.map { $0 == 1 ? .green : nil })
}

/// After a refused label, the window reads the photo again. Until it has found out that this is
/// another photo, that one is in view and still selected.
@MainActor
@Test func aSecondKeyNeverLabelsThePhotoThatTookThePlace() async throws {
    let browser = try await ShuffledBrowser(showsSubfolders: true)
    defer { browser.remove() }
    let model = browser.model
    let old = try await browser.selectPhotoThatIsReplacedAndMoved()
    try #require(model.selection.itemIDs == [old])
    let details = await browser.holdReadsOfSelectedPhoto()
    let failures = model.failedChangeCount
    #expect(model.performPhotoKey(try TypedKey.eight.event()))
    let first = try #require(model.newestChange)
    await waitUntil { model.failedChangeCount > failures && browser.catalog.isHolding && details.didEnter }
    #expect(model.performPhotoKey(try TypedKey.eight.event(.shift)))
    #expect(model.labelError?.userMessage == stillChanging)
    #expect(model.selection.itemIDs == [old])
    browser.releaseReads()
    await first.value
    await model.newestChange?.value
    #expect(model.labelError == .itemMoved)
    #expect(try browser.item(old).colorLabel == nil)
    #expect(!model.selection.contains(old))
}

/// The photo stays in view, so nobody has to wait for the filter.
@MainActor
@Test func labelKeysNeedNoAnswerOfTheFilter() async throws {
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
    await model.refreshLibrary()
    await waitUntil { probe.searches.count == 1 }
    #expect(model.performPhotoKey(try TypedKey.six.event()))
    #expect(model.performPhotoKey(try TypedKey.nine.event(.shift)))
    #expect(model.performPhotoKey(try TypedKey.six.event()))
    #expect(model.labelError == nil)
    try await model.requireChangesToEnd()
    #expect(probe.endedCount == 0)
    #expect(browser.shown == all && model.selectedItemID == all[1])
    #expect(try all.map { try browser.item($0).colorLabel } == [.blue, .red] + Array(repeating: nil, count: 10))
}

// MARK: - The menus

private let choices = ["No label", "Red label", "Yellow label", "Green label", "Blue label", "Purple label"]

@MainActor
private func labels(in menu: NSMenu, _ title: String = "Color Label") throws -> NSMenu {
    menu.update()
    let submenu = try #require(menu.items.first { $0.title == title }?.submenu, "\(title) in \(menuTitles(menu))")
    submenu.update()
    return submenu
}

@MainActor
@Test func onlyThePhotoMenuHasTheLabelKeys() throws {
    let (model, _) = try makeKeywordModel()
    try model.select(["beach.jpg"])
    let photo = try #require(model.selectedItem)
    // Without its parent, a submenu of SwiftUI stops working.
    let menuBar = NSHostingMenu(rootView: PhotoMenuItems(model: model))
    let bar = try labels(in: menuBar)
    #expect(menuTitles(bar) == choices + ["-"] + choices.map { "\($0), then next photo" })
    let characters = ["u", "6", "7", "8", "9", "p"]
    #expect(bar.items.prefix(6).map(\.keyEquivalent) == characters)
    #expect(bar.items.prefix(6).allSatisfy { $0.keyEquivalentModifierMask == [] })
    #expect(bar.items.suffix(6).map(\.keyEquivalent) == characters)
    #expect(bar.items.suffix(6).allSatisfy { $0.keyEquivalentModifierMask == .shift })

    let photoMenu = model.makePhotoMenu(for: photo.id, photo)
    let library = NSHostingMenu(rootView: LibraryMenuItems(model: model))
    let view = NSHostingMenu(rootView: GridMenuItems(model: model))
    for menu in [
        try labels(in: photoMenu), try labels(in: library, "Folder Color Label"), try labels(in: view, "Filter by Color Label"),
    ] {
        #expect(menuTitles(menu) == choices)
        #expect(menu.items.allSatisfy { $0.keyEquivalent.isEmpty })
    }
    // A gray item would still take the letter that I type into a text.
    model.selectItem(nil)
    let without = NSHostingMenu(rootView: PhotoMenuItems(model: model))
    #expect(try labels(in: without).items.allSatisfy { $0.isEnabled || $0.isSeparatorItem })
}

@MainActor
@Test func thePhotoMenuLabelsAndGoesToTheNextPhoto() async throws {
    // Without it, an item of a menu does nothing.
    _ = NSApplication.shared
    let (model, _) = try makeKeywordModel()
    var expected = try model.savedLabels()
    try model.select(["beach.jpg"])
    model.menuBarDidOpen()
    let menu = NSHostingMenu(rootView: PhotoMenuItems(model: model))
    let labels = try labels(in: menu)
    let item = try #require(labels.items.first { $0.title == "Green label, then next photo" })
    #expect(NSApplication.shared.sendAction(try #require(item.action), to: item.target, from: item))
    withExtendedLifetime(menu) {}
    await model.newestChange?.value
    expected["beach.jpg"] = .green
    #expect(try model.savedLabels() == expected)
    #expect(model.selectedItem?.displayName == "clip.mkv")
}
#endif
