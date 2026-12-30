// Covers system invariant S9 in docs/ARCHITECTURE.md where the selection is ahead of the window.
// Scenario: features/labeling/label-with-one-key.feature
// At random: PhotosKeyboardTests.
#if DEBUG
import AppKit
import Testing
import ChidoriDomain
@testable import ChidoriApp

/// What selects another photo than the user sees selected, without a key or click of his right then.
enum SelectedByApp: CaseIterable {
    case goToFolderInOpenOne, goToAnotherFolder, filter, checkFoundThePhoto, start
}

/// How the user asks for a label.
enum LabelWay: CaseIterable {
    case key, buttonPressed, menuOpened
}

/// The photo that looks selected before, and the one that chidori selects.
@MainActor
private struct Scene {
    let browser: ShuffledBrowser
    let app: HostedApp
    let before: Int64
    let next: Int64
    let change: () async throws -> Void

    var model: AppModel { browser.model }

    init(_ way: SelectedByApp) async throws {
        browser = try await ShuffledBrowser(order: way == .start ? .random : .filename)
        (before, next) = (browser.shown[2], way == .goToAnotherFolder
            ? try browser.ids(in: browser.other)[1] : browser.shown[3])
        var model = browser.model
        if way == .filter {
            model.selectItem(next)
            await model.chooseLabel(.yellow, for: model.photosNow)
        }
        model.selectItem(way == .start ? next : before)
        if way == .start {
            try browser.quit(progressDelay: .milliseconds(1))
            model = browser.model
        }
        app = await HostedApp.open(model)
        change = { [app, browser, model, before, next] in
            switch way {
            case .goToFolderInOpenOne: await model.selectFolder(browser.trip.id, activating: try browser.item(next))
            case .goToAnotherFolder: await model.selectFolder(browser.other.id, activating: try browser.item(next))
            case .filter: model.setFilter(MediaFilter(labels: [.yellow]))
            case .checkFoundThePhoto:
                // The file of the selected photo is now that of the other one.
                try browser.report(next, for: before)
                try browser.move(before, to: browser.other)
                await model.refreshLibrary()
            case .start:
                // If the first order takes long, the window shows the photos before one is selected.
                let launch = try await browser.startHeld { await $0.start() }
                await waitUntil { model.orderProgress != nil }
                let gate = ReadGate()
                browser.readGates.append(gate)
                browser.items.afterNextItemsRead { gate.pass() }
                browser.catalog.release()
                await waitUntil { gate.didEnter && app.photoGrid != nil }
                await app.settle()
                gate.release()
                await launch.value
            }
        }
    }

    func label(_ id: Int64) throws -> ChidoriDomain.Label? { try browser.item(id).colorLabel }

    func close() {
        app.close()
        browser.remove()
    }
}

@MainActor
private extension HostedApp {
    static func open(_ model: AppModel) async -> HostedApp {
        let app = await HostedApp(model, size: NSSize(width: 1_440, height: 850))
        app.window.isInFront = true
        await app.settle()
        return app
    }
}

extension WindowTests {
    /// The selection has changed, and the window hasn't drawn it yet.
    @available(macOS 27, *)
    @Test(arguments: SelectedByApp.allCases, LabelWay.allCases)
    func nothingChangesBeforeISeeWhatChidoriSelected(way: SelectedByApp, label: LabelWay) async throws {
        let scene = try await Scene(way)
        defer { scene.close() }
        let (model, app, next) = (scene.model, scene.app, scene.next)
        let labelBefore = try scene.label(next)
        let key = try TypedKey.eight.event(in: app.window)
        var began: PhotosMeant?
        var seen: Set<Int64>?
        @MainActor func begin() {
            // Another folder first has nothing selected.
            guard model.selection == MediaSelection(next) else { return waitForChange() }
            seen = app.photosSeenSelected
            switch label {
            // Before the first photos, no view gets keys, but the menu does.
            case .key: _ = model.performPhotoKey(key)
            case .buttonPressed: began = model.photosNow
            case .menuOpened:
                model.menuDidOpen()
                began = model.photosOfMenuItem
            }
        }
        @MainActor func waitForChange() { rightAfterChange(of: { model.selection }) { begin() } }
        waitForChange()
        try await scene.change()
        await waitUntil { seen != nil }
        try #require(seen?.contains(next) == false, "the window doesn't show it yet")
        await app.settle()
        #expect(app.photosSeenSelected == [next])
        if let began { await model.chooseLabel(.green, for: began) }
        await model.newestChange?.value
        #expect(try scene.label(next) == labelBefore && scene.label(scene.before) == nil)
        #expect(model.labelError == .itemMoved)

        try app.press(.eight)
        await model.newestChange?.value
        #expect(try scene.label(next) == .green, "now I see it")
    }

    /// While the window is busy with drawing, macOS keeps the keys for later.
    @Test(arguments: SelectedByApp.allCases)
    func aKeyThatHadToWaitIsAboutWhatISawThen(way: SelectedByApp) async throws {
        let scene = try await Scene(way)
        defer { scene.close() }
        let labelBefore = try scene.label(scene.next)
        let pressed = ProcessInfo.processInfo.systemUptime
        try await scene.change()
        await waitUntil { scene.model.selection == MediaSelection(scene.next) }
        await scene.app.settle()
        try #require(scene.app.photosSeenSelected == [scene.next])
        try scene.app.press(.eight, at: pressed)
        await scene.model.newestChange?.value
        #expect(try scene.label(scene.next) == labelBefore && scene.label(scene.before) == nil)
        #expect(scene.model.labelError == .itemMoved)
    }

    /// The progress takes the place of the photos. After canceling, they are selected before they are back.
    @available(macOS 27, *)
    @Test func aKeyLabelsNothingWhileThePhotosAreGoneFromTheWindow() async throws {
        let browser = try await ShuffledBrowser()
        defer { browser.remove() }
        let photo = browser.shown[2]
        browser.model.selectItem(photo)
        try browser.quit(progressDelay: .milliseconds(1))
        let model = browser.model
        await model.start()
        let app = await HostedApp.open(model)
        defer { app.close() }
        try #require(app.photosSeenSelected == [photo])
        let opening = try await browser.startHeld { await $0.selectFolder(browser.other.id) }
        await waitUntil { model.hasLeftFolder && app.photoGrid == nil }
        let key = try TypedKey.eight.event(in: app.window)
        let pressed = ProcessInfo.processInfo.systemUptime
        var wasGone = false
        rightAfterChange(of: { model.selectedSource }) {
            wasGone = app.photoGrid == nil && model.canChangePhotos && model.selection == MediaSelection(photo)
            _ = model.performPhotoKey(key)
        }
        await model.cancelOrder()
        browser.catalog.release()
        await opening.value
        try #require(wasGone)
        await model.newestChange?.value
        #expect(try browser.item(photo).colorLabel == nil)
        await app.settle()
        try app.press(.eight, at: pressed)
        await model.newestChange?.value
        #expect(try browser.item(photo).colorLabel == nil, "it was gone when I pressed the key")
        try app.press(.eight)
        await model.newestChange?.value
        #expect(try browser.item(photo).colorLabel == .green)
    }

    /// My own keys select the photo, so I don't have to wait until it looks selected. That stays so while
    /// a refresh finds nothing new.
    @Test(arguments: [false, true], [false, true])
    func aLabelKeyRightAfterMyOwnKeyIsForTheNewPhoto(isLoupe: Bool, isRefreshed: Bool) async throws {
        let browser = try await ShuffledBrowser(order: .filename)
        defer { browser.remove() }
        let (model, photos) = (browser.model, browser.shown)
        model.selectItem(photos[2])
        let app = await HostedApp.open(model)
        defer { app.close() }
        if isLoupe { model.openLoupe() }
        await app.settle()
        let pressed = ProcessInfo.processInfo.systemUptime
        func press(_ key: TypedKey, _ modifiers: NSEvent.ModifierFlags = []) throws {
            if isRefreshed { model.updateSelection(from: browser.shown) }
            try app.pressAtOnce(key, modifiers, at: pressed)
        }
        try press(.eight, .shift)
        // The grid draws at once what its own keys select.
        if isLoupe { #expect(app.photosSeenSelected == [photos[2]], "the window is behind") }
        try press(.six)
        try press(.nine, .shift)
        try #require(app.window.firstResponder).keyDown(with: try app.keyEvent(.right))
        try press(.seven)
        await model.newestChange?.value
        #expect(try model.savedLabels(Array(photos[1...5])) == [nil, .green, .blue, nil, .yellow])
        #expect(model.labelError == nil)
    }

    /// The grid has the new photos before it has cells for them.
    @Test func aKeyLabelsNothingBeforeThePhotosHaveCells() async throws {
        let browser = try await ShuffledBrowser(order: .filename)
        defer { browser.remove() }
        let (model, photo) = (browser.model, browser.shown[3])
        model.selectItem(browser.shown[2])
        let app = await HostedApp.open(model)
        defer { app.close() }
        try app.focusPhotos()
        let grid = try #require(app.photoGrid)
        model.selection = MediaSelection(photo)
        grid.reloadData()
        grid.coordinator?.showed(model.selection, revision: model.selectionRevision)
        try app.pressAtOnce(.eight)
        await model.newestChange?.value
        #expect(try browser.item(photo).colorLabel == nil)
        await app.settle()
        try app.pressAtOnce(.eight)
        await model.newestChange?.value
        #expect(try browser.item(photo).colorLabel == .green)
    }

    /// I open or leave Loupe view myself, so a key right after that is for what I go to.
    @Test func aLabelKeyRightAfterOpeningLoupeViewIsForItsPhoto() async throws {
        let browser = try await ShuffledBrowser(order: .filename)
        defer { browser.remove() }
        let (model, photos) = (browser.model, browser.shown)
        let app = await HostedApp.open(model)
        defer { app.close() }
        try await app.click(2, in: try app.grid())
        try await app.click(3, in: try app.grid(), .command)
        let active = try #require(model.selectedItemID)
        let other = try #require(model.selection.itemIDs.subtracting([active]).first)
        let pressed = ProcessInfo.processInfo.systemUptime
        model.openLoupe()
        try app.pressAtOnce(.eight, at: pressed)
        await model.newestChange?.value
        #expect(try model.savedLabels([active, other]) == [.green, nil])
        await app.settle()
        model.closeLoupe()
        try app.pressAtOnce(.six, at: pressed)
        await model.newestChange?.value
        #expect(try model.savedLabels([active, other]) == [.red, .red])
        // Also if the key had to wait until the window had drawn it.
        await app.settle()
        try app.pressAtOnce(.seven, at: pressed)
        await model.newestChange?.value
        #expect(try model.savedLabels([active, other]) == [.yellow, .yellow])
        model.openLoupe()
        await app.settle()
        try app.pressAtOnce(.nine, at: pressed)
        await model.newestChange?.value
        #expect(try model.savedLabels([active, other]) == [.blue, .yellow])
    }
}
#endif
