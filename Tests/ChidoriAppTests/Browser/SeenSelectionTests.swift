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
    case goToFolderInOpenOne, goToAnotherFolder, filter, otherPhotoLeft, start
}

/// How the user asks for a label.
enum LabelWay: CaseIterable {
    case key, buttonPressed, menuOpened, contextMenuOpened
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
        // One of these two leaves the folder, so only the other one stays selected.
        if way == .otherPhotoLeft { model.toggleItem(next) }
        app = await HostedApp.open(model)
        change = { [app, browser, model, before, next] in
            switch way {
            case .goToFolderInOpenOne: await model.selectFolder(browser.trip.id, activating: try browser.item(next))
            case .goToAnotherFolder: await model.selectFolder(browser.other.id, activating: try browser.item(next))
            case .filter: model.setFilter(MediaFilter(labels: [.yellow]))
            case .otherPhotoLeft:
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
            case .contextMenuOpened:
                began = model.photosInMenu(model.selection, areSelected: true, clicked: nil).meant
            }
        }
        @MainActor func waitForChange() { rightAfterChange(of: { model.selection }) { begin() } }
        waitForChange()
        try await scene.change()
        await waitUntil { seen != nil }
        try #require(seen != nil && seen != [next], "the window doesn't show it yet")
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

    /// The model hears a turn later that they are gone for good (`photosGo`).
    @Test func aKeyLabelsNothingRightAfterThePhotosHaveGone() async throws {
        let browser = try await ShuffledBrowser(order: .filename)
        defer { browser.remove() }
        let (model, photo) = (browser.model, browser.shown[2])
        model.selectItem(photo)
        let app = await HostedApp.open(model)
        defer { app.close() }
        try #require(model.looksSelected)
        let grid = try #require(app.photoGrid)
        ThumbnailGridView.dismantleNSView(
            try #require(grid.enclosingScrollView), coordinator: try #require(grid.coordinator))
        _ = model.performPhotoKey(try TypedKey.eight.event(in: app.window))
        await model.newestChange?.value
        #expect(try browser.item(photo).colorLabel == nil)
    }

    /// I leave Loupe view myself, also if a refresh that finds nothing new comes right then.
    @Test func aRefreshRightAfterLeavingLoupeViewRefusesNoKey() async throws {
        let browser = try await ShuffledBrowser(order: .filename)
        defer { browser.remove() }
        let (model, photos) = (browser.model, browser.shown)
        model.selectItem(photos[2])
        model.extendSelection(to: photos[3])
        let app = await HostedApp.open(model)
        defer { app.close() }
        model.openLoupe()
        await app.settle()
        model.stepToPhoto(forward: true)
        await app.settle()
        model.closeLoupe()
        model.updateSelection(from: photos)
        _ = model.performPhotoKey(try TypedKey.eight.event(in: app.window))
        await model.newestChange?.value
        #expect(try model.savedLabels(Array(photos[1...4])) == [nil, .green, .green, nil])
    }

    /// From the grid to Loupe view or back, SwiftUI can take the old view away before it makes the new one. I
    /// see photos all the time then, so a key that had to wait still counts.
    @Test func theNewViewCanComeAfterTheOldOneHasGone() async throws {
        let browser = try await ShuffledBrowser(order: .filename)
        defer { browser.remove() }
        let (model, photo) = (browser.model, browser.shown[2])
        model.selectItem(photo)
        let app = await HostedApp.open(model)
        defer { app.close() }
        let grid = try #require(app.photoGrid)
        let pressed = ProcessInfo.processInfo.systemUptime
        ThumbnailGridView.dismantleNSView(
            try #require(grid.enclosingScrollView), coordinator: try #require(grid.coordinator))
        let large = NSObject()
        model.seenPhotos.selection.noteComing(of: ObjectIdentifier(large))
        model.windowShows(model.selection, revision: model.selectionRevision, in: large)
        // What the model does in the next turn comes before this.
        await Task { @MainActor in }.value
        #expect(model.seenPhotos.selection.looked(MediaSelection(photo), at: pressed))
    }

    /// SwiftUI can bring a view up to date once more that is about to go.
    @Test func onlyTheNewViewSaysWhatLooksSelected() {
        let (grid, large) = (NSObject(), NSObject())
        var seen = SeenSelection()
        seen.noteComing(of: ObjectIdentifier(grid))
        seen.noteShown(MediaSelection(1), revision: 1, in: ObjectIdentifier(grid), at: 1)
        seen.noteChange(to: MediaSelection(2), revision: 2)
        seen.noteComing(of: ObjectIdentifier(large))
        seen.noteShown(MediaSelection(2), revision: 2, in: ObjectIdentifier(grid), at: 2)
        #expect(!seen.looked(MediaSelection(2), at: 3))
        seen.noteShown(MediaSelection(2), revision: 2, in: ObjectIdentifier(large), at: 4)
        #expect(!seen.looked(MediaSelection(2), at: 3))
        #expect(seen.looked(MediaSelection(2), at: 5))
    }

    /// I open or leave Loupe view myself, so a key right after that is for what I selected.
    @Test func aLabelKeyRightAfterOpeningOrLeavingLoupeViewIsForAllSelectedPhotos() async throws {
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
        #expect(try model.savedLabels([active, other]) == [.green, .green])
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
        #expect(try model.savedLabels([active, other]) == [.blue, .blue])
    }

    /// The large photo stays, so only the number and the filmstrip say that another one isn't selected anymore.
    @available(macOS 27, *)
    @Test func nothingChangesInLoupeViewBeforeISeeThatAnotherPhotoWasDeselected() async throws {
        let browser = try await ShuffledBrowser(order: .filename)
        defer { browser.remove() }
        let (model, photos) = (browser.model, Array(browser.shown[2...4]))
        model.selectItem(photos[0])
        model.extendSelection(to: photos[2])
        model.openLoupe()
        let app = await HostedApp.open(model)
        defer { app.close() }
        try #require(app.photosSeenSelected == Set(photos))
        let key = try TypedKey.eight.event(in: app.window)
        let pressed = ProcessInfo.processInfo.systemUptime
        var seen: Set<Int64>?
        @MainActor func waitForChange() {
            rightAfterChange(of: { model.selection }) {
                guard model.selection.itemIDs == Set(photos[...1]) else { return waitForChange() }
                seen = app.photosSeenSelected
                _ = model.performPhotoKey(key)
            }
        }
        waitForChange()
        try browser.move(photos[2], to: browser.other)
        await model.refreshLibrary()
        await waitUntil { seen != nil }
        try #require(seen == Set(photos), "the window doesn't show it yet")
        await model.newestChange?.value
        #expect(try model.savedLabels(photos) == [nil, nil, nil])
        #expect(model.labelError == .itemsMoved)

        await app.settle()
        #expect(app.photosSeenSelected == Set(photos[...1]))
        try app.press(.eight, at: pressed)
        await model.newestChange?.value
        #expect(try model.savedLabels(photos) == [nil, nil, nil], "I pressed it while all three looked selected")
        try app.press(.eight)
        await model.newestChange?.value
        #expect(try model.savedLabels(photos) == [.green, .green, nil])
    }
}
#endif
