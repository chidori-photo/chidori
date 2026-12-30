// Scenarios: features/browsing/selection.feature and features/labeling/label-with-one-key.feature
#if DEBUG
import AppKit
import SwiftUI
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

/// Who has the keyboard when photos come into the window, and which photo a key reaches then.
private enum Elsewhere: CaseIterable {
    case folderTree, rightPanel, keywordField
}

@MainActor
private extension HostedApp {
    static func open(_ browser: ShuffledBrowser) async -> HostedApp {
        let app = await HostedApp(browser.model, size: NSSize(width: 1_440, height: 850))
        app.window.isInFront = true
        return app
    }

    /// Opens a folder without a click in the tree, as Go to Folder does.
    func open(_ folder: Folder) async throws {
        await model.selectFolder(folder.id)
        try #require(model.openContents?.folder?.id == folder.id)
        await settle()
    }

    func giveKeyboard(to place: Elsewhere) async throws -> NSResponder {
        if place != .folderTree {
            model.showsRightPanel = true
            await settle()
        }
        let view = switch place {
        case .folderTree: try folderTree() as NSView
        case .rightPanel: try panelList()
        case .keywordField: try #require(keywordField)
        }
        try #require(window.makeFirstResponder(view))
        print("PROBE at once", place, view.acceptsFirstResponder, type(of: window.firstResponder!), window.firstResponder === view)
        await settle()
        print("PROBE settled", place, type(of: window.firstResponder!), window.firstResponder === view)
        return try #require(window.firstResponder)
    }

    /// Chooses an item in a menu below the photos. SwiftUI fills that menu only when it opens, which would
    /// be on the user's screen, so this makes one of the same view.
    func chooseBelowPhotos(_ item: String) async throws {
        let menu = NSHostingMenu(rootView: HStack {
            PhotoRatingButton(model: model, isShort: false)
            PhotoLabelButton(model: model, isShort: false)
        })
        menu.update()
        let submenus = menu.items.compactMap(\.submenu)
        submenus.forEach { $0.update() }
        let choice = try #require(submenus.flatMap(\.items).first { $0.title == item }, "\(menuTitles(menu))")
        #expect(NSApplication.shared.sendAction(try #require(choice.action), to: choice.target, from: choice))
        withExtendedLifetime(menu) {}
        await model.newestChange?.value
        await settle()
    }
}

extension WindowTests {
    // MARK: - The photos get it

    /// The window opens first, as in the app, or with the photos in it.
    @Test(arguments: [true, false], [true, false])
    func afterALaunchTheRestoredPhotoHasTheKeyboard(opensFirst: Bool, isOnScreen: Bool) async throws {
        let browser = try await ShuffledBrowser(order: .filename)
        defer { browser.remove() }
        let photo = browser.shown[2]
        browser.model.selectItem(photo)
        try browser.quit()
        if !opensFirst { await browser.model.start() }
        let app = await HostedApp.open(browser)
        defer { app.close() }
        if isOnScreen { app.window.openForSheets() }
        if opensFirst { await browser.model.start() }
        await app.settle()
        try #require(browser.model.selection == MediaSelection(photo))
        app.expectKeyboard(in: try app.grid())
        try app.press(.eight)
        await browser.model.newestChange?.value
        #expect(try browser.item(photo).colorLabel == .green)
        try await app.press(.space)
        app.expectKeyboard(in: try #require(app.largePhoto))
    }

    /// With the same views, as SwiftUI does it, and with new ones.
    @Test(arguments: [true, false], [true, false])
    func theWindowThatOpensAgainHasItsPhotosReady(hasSameViews: Bool, isLoupe: Bool) async throws {
        let browser = try await ShuffledBrowser(order: .filename)
        defer { browser.remove() }
        browser.model.selectItem(browser.shown[2])
        let app = await HostedApp.open(browser)
        if isLoupe { browser.model.openLoupe() }
        await app.settle()
        app.closeForGood()
        await app.settle()
        let next = hasSameViews ? app : await HostedApp.open(browser)
        defer { next.closeForGood() }
        if hasSameViews { await next.reopen() }
        await next.settle()
        next.expectKeyboard(in: try isLoupe ? #require(next.largePhoto) : next.grid())
    }

    /// The menus below the photos go away with them.
    @Test(arguments: ["nothing", "grid", "filmstrip", "Sort order"])
    func anotherFolderHasTheKeyboard(before: String) async throws {
        let browser = try await ShuffledBrowser(order: .filename)
        defer { browser.remove() }
        let app = await HostedApp.open(browser)
        defer { app.close() }
        let view: NSView? = switch before {
        case "nothing": nil
        case "grid": try app.grid()
        case "filmstrip": try #require(app.filmstrip)
        default: try #require(try await app.keyboardStops().first { $0.name == before }).view
        }
        try #require(app.window.makeFirstResponder(view))
        await app.settle()
        try await app.open(browser.other)
        app.expectKeyboard(in: try app.grid())
        try await app.open(browser.trip)
        app.expectKeyboard(in: try app.grid(), "and back")
        try await app.press(.right)
        #expect(app.model.selection.count == 1)
    }

    @Test func photosHaveTheKeyboardAfterTheTreeWasHiddenInAnEmptyFolder() async throws {
        let browser = try await ShuffledBrowser(order: .filename)
        defer { browser.remove() }
        let app = await HostedApp.open(browser)
        defer { app.close() }
        // The library's own folder has no photos.
        try await app.open(try #require(app.model.folderRows.first { $0.folder.path.displayPath == "Library" }).folder)
        try #require(app.model.panels?.photos == nil)
        _ = try await app.giveKeyboard(to: .folderTree)
        app.model.toggleSidebar()
        await waitUntil {
            try? app.finishSliding()
            return app.model.isSidebarHidden == true
        }
        try await app.open(browser.trip)
        app.expectKeyboard(in: try app.grid())
    }

    // MARK: - I stay where I am

    @Test(arguments: Elsewhere.allCases)
    fileprivate func whoeverIsElsewhereStaysThere(place: Elsewhere) async throws {
        let browser = try await ShuffledBrowser(order: .filename)
        defer { browser.remove() }
        let model = browser.model
        model.selectItem(browser.shown[2])
        let app = await HostedApp.open(browser)
        defer { app.close() }
        let keyboard = try await app.giveKeyboard(to: place)
        func expectItStays(_ comment: String) {
            let stays = app.window.firstResponder === keyboard
            print("PROBE later", place, comment, type(of: app.window.firstResponder!), stays)
            #expect(stays, "\(comment)")
        }
        try await app.open(browser.other)
        expectItStays("another folder")
        // The photos go away and come back.
        await model.filter(labels: [.red])
        await app.settle()
        try #require(model.panels?.photos == nil)
        expectItStays("no photo fits the filter")
        await model.filter()
        await app.settle()
        try #require(model.panels?.photos != nil)
        expectItStays("without the filter")
    }

    /// A slow folder takes the photos away, and canceling brings Loupe view back.
    @Test func theTreeKeepsTheKeyboardWhenLoupeViewComesBack() async throws {
        let browser = try await ShuffledBrowser(progressDelay: .milliseconds(1))
        defer { browser.remove() }
        let model = browser.model
        model.selectItem(browser.shown[2])
        let app = await HostedApp.open(browser)
        defer { app.close() }
        model.openLoupe()
        await app.settle()
        let tree = try await app.giveKeyboard(to: .folderTree)
        let opening = try await browser.startHeld { await $0.selectFolder(browser.other.id) }
        await waitUntil { model.orderProgress != nil }
        await app.settle()
        try #require(app.largePhoto == nil)
        await model.cancelOrder()
        browser.catalog.release()
        await opening.value
        await app.settle()
        try #require(app.largePhoto != nil)
        #expect(app.window.firstResponder === tree)
    }

    @Test func theArrowKeysGoFromFolderToFolderInTheTree() async throws {
        let browser = try await ShuffledBrowser(order: .filename)
        defer { browser.remove() }
        let app = await HostedApp.open(browser)
        defer { app.close() }
        let tree = try app.folderTree()
        try #require(app.window.makeFirstResponder(tree))
        var opened: [Int64?] = []
        for key in [HostedApp.Key.up, .down, .up] {
            let before = app.model.openContents?.folder?.id
            try await app.press(key)
            await waitUntil { app.model.openContents.map { $0.folder?.id != before } == true }
            await app.settle()
            #expect(app.window.firstResponder === tree)
            opened.append(app.model.openContents?.folder?.id)
        }
        #expect(opened == [browser.other.id, browser.trip.id, browser.other.id])
    }

    /// It has a keyboard focus of its own, and the photos wait behind it.
    @Test func aSheetKeepsTheKeysWhileAFolderOpens() async throws {
        let browser = try await ShuffledBrowser(order: .filename)
        defer { browser.remove() }
        let app = await HostedApp.open(browser)
        defer { app.close() }
        app.window.openForSheets()
        let sheet = PretendWindow(
            contentRect: NSRect(x: 0, y: 0, width: 300, height: 100), styleMask: .titled, backing: .buffered, defer: false)
        sheet.isReleasedWhenClosed = false
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 200, height: 24))
        sheet.contentView?.addSubview(field)
        app.window.beginSheet(sheet, completionHandler: nil)
        app.window.isInFront = false
        app.window.isBehindSheet = true
        sheet.isInFront = true
        try #require(sheet.makeFirstResponder(field))
        try await app.open(browser.other)
        #expect(field.currentEditor() != nil && sheet.firstResponder === field.currentEditor())
        #expect(sheet.isKeyWindow && !app.window.isKeyWindow)
        app.window.endSheet(sheet)
        app.expectKeyboard(in: try app.grid(), "once the sheet is closed")
    }

    // MARK: - I go on with the photos

    @Test func switchingToLoupeViewAndBackGoesOnWithThePhotos() async throws {
        let browser = try await ShuffledBrowser(order: .filename)
        defer { browser.remove() }
        browser.model.selectItem(browser.shown[2])
        let app = await HostedApp.open(browser)
        defer { app.close() }
        for place in Elsewhere.allCases {
            _ = try await app.giveKeyboard(to: place)
            app.model.openLoupe()
            await app.settle()
            app.expectKeyboard(in: try #require(app.largePhoto), "\(place)")
            _ = try await app.giveKeyboard(to: place)
            app.model.closeLoupe()
            await app.settle()
            app.expectKeyboard(in: try app.grid(), "\(place)")
        }
    }

    @Test(arguments: [("Rating", "3 stars"), ("Color label", "Green label")])
    func afterAMenuBelowThePhotosTheKeysAreAboutThem(menu: String, item: String) async throws {
        let browser = try await ShuffledBrowser(order: .filename)
        defer { browser.remove() }
        let photo = browser.shown[2]
        let app = await HostedApp.open(browser)
        defer { app.close() }
        app.model.selectItem(photo)
        await waitUntil { app.model.selectedItem != nil }
        await app.settle()
        let button = try #require(try await app.keyboardStops().first { $0.name.hasPrefix(menu) }).view
        try #require(app.window.makeFirstResponder(button))
        await app.settle()
        try await app.chooseBelowPhotos(item)
        let changed = try browser.item(photo)
        #expect(changed.colorLabel == .green || changed.rating == .stars(.three))
        app.expectKeyboard(in: try app.grid())
        try app.press(.six)
        await app.model.newestChange?.value
        #expect(try browser.item(photo).colorLabel == .red)

        // With the mouse, the button doesn't get the keyboard.
        let tree = try await app.giveKeyboard(to: .folderTree)
        try await app.chooseBelowPhotos(item)
        #expect(app.window.firstResponder === tree)
    }

    // MARK: - Which photos the keys reach (S9)

    /// The first order can take long. Then the window opens, and shows the photos before chidori has
    /// found out which one was selected.
    @Test func aKeyLabelsTheRestoredPhotoOnlyOnceItIsSelected() async throws {
        let browser = try await ShuffledBrowser()
        defer { browser.remove() }
        let photo = browser.shown[2]
        browser.model.selectItem(photo)
        try browser.quit(progressDelay: .milliseconds(1))
        let model = browser.model
        let app = await HostedApp.open(browser)
        defer { app.close() }
        let launch = try await browser.startHeld { await $0.start() }
        await waitUntil { model.orderProgress != nil }
        let gate = ReadGate()
        browser.readGates.append(gate)
        browser.items.afterNextItemsRead { gate.pass() }
        browser.catalog.release()
        await waitUntil { gate.didEnter && app.photoGrid != nil }
        await app.settle()
        app.expectKeyboard(in: try app.grid())
        try #require(model.selection.isEmpty)
        try app.press(.eight)
        await model.newestChange?.value
        #expect(model.labelError == .nothingSelected)
        gate.release()
        await launch.value
        await app.settle()
        #expect(try browser.item(photo).colorLabel == nil)
        #expect(app.photosSeenSelected == [photo])
        try app.press(.eight)
        await model.newestChange?.value
        #expect(try browser.item(photo).colorLabel == .green, "now I see it")
    }

    /// Go to Folder selects a photo there as soon as the folder is read. The keys before and right
    /// then reach nothing that the window doesn't show yet.
    @Test(arguments: [true, false])
    func aKeyLabelsNothingBeforeISeeTheFolder(isShuffled: Bool) async throws {
        let browser = try await ShuffledBrowser(order: isShuffled ? .random : .filename)
        defer { browser.remove() }
        let model = browser.model
        let (before, next) = (browser.shown[2], try #require(try browser.ids(in: browser.other).last))
        model.selectItem(before)
        let app = await HostedApp.open(browser)
        defer { app.close() }
        try app.focusPhotos()
        await app.settle()
        // Runs at once, up to its first `await`.
        let opening = Task.immediate { [item = try browser.item(next)] in
            await model.selectFolder(browser.other.id, activating: item)
        }
        try #require(model.isLeavingFolder)
        try app.press(.eight)
        try app.press(.three, .shift)
        #expect(app.photosSeenSelected == [before])
        await model.newestChange?.value
        #expect(try browser.item(before).colorLabel == nil && browser.item(before).rating == .unrated)
        var seen: Set<Int64>?
        onNextChange(of: { model.selection }) {
            seen = app.photosSeenSelected
            try? app.press(.six)
        }
        await opening.value
        await waitUntil { seen != nil }
        await model.newestChange?.value
        await app.settle()
        #expect(try browser.item(before).colorLabel == nil)
        #expect(try browser.item(next).colorLabel == (seen == [next] ? .red : nil))
        #expect(app.photosSeenSelected == [next])
        try app.press(.eight)
        await model.newestChange?.value
        #expect(try browser.item(next).colorLabel == .green, "now I see it")
    }

    /// Whenever a key is pressed, it changes the photos that look selected at that moment, or none: while
    /// folders open, are canceled or have just been read, while a filter or a refresh selects others, and if
    /// the key had to wait for that. Only my own keys and clicks may be ahead of the window. Once the window has
    /// come to rest, the key works.
    @Test(arguments: 1...5 as ClosedRange<UInt64>)
    func aKeyChangesOnlyPhotosThatLookSelected(seed: UInt64) async throws {
        var random = SeededKeys(state: seed)
        let browser = try await ShuffledBrowser(order: seed.isMultiple(of: 2) ? .filename : .random)
        defer { browser.remove() }
        let model = browser.model
        let app = await HostedApp.open(browser)
        defer { app.close() }
        let folders = [browser.trip, browser.day, browser.other]
        let all = try folders.flatMap { try browser.ids(in: $0) }
        let keys: [(TypedKey, ChidoriDomain.Label)] = [(.six, .red), (.seven, .yellow), (.eight, .green), (.nine, .blue)]
        var keyCount = 0
        var changedCount = 0

        /// Without waiting for the window before.
        ///
        /// - Parameter earlier: When the key was pressed, and what looked selected then, if it had to wait.
        /// - Returns: Whether exactly what looked selected has changed.
        @discardableResult
        func press(_ earlier: (time: TimeInterval, seen: Set<Int64>)? = nil, atOnce: Bool = false) async throws -> Bool {
            let seen = earlier?.seen ?? app.photosSeenSelected
            let folder = "\(app.photoGrid?.accessibilityLabel() ?? "no grid"), \(model.openContents?.opened.name ?? "leaving"), \(model.selection)"
            let isAtPhotos = app.window.firstResponder === app.window || app.window.firstResponder is any PhotoKeyView
            let before = try model.savedLabels(all)
            // Another one than all photos have, so that each photo reached is noticed.
            let (key, label) = try #require(keys.shuffled(using: &random).first { !before.contains($0.1) }
                ?? keys.first { key in !seen.contains { id in before[all.firstIndex(of: id)!] == key.1 } })
            try atOnce ? app.pressAtOnce(key) : app.press(key, at: earlier?.time)
            await model.newestChange?.value
            let after = try model.savedLabels(all)
            let changed = Set(zip(all, zip(before, after)).filter { $0.1.0 != $0.1.1 }.map(\.0))
            #expect(
                changed.isEmpty || isAtPhotos && changed == seen,
                "seed \(seed), key \(keyCount): \(changed) changed, and \(seen) looked selected in \(folder)")
            #expect(changed.allSatisfy { after[all.firstIndex(of: $0)!] == label })
            keyCount += 1
            changedCount += changed.isEmpty ? 0 : 1
            return changed == seen
        }

        /// Presses a key while `change` is under way: right after it has selected something, or at any time.
        func press(during change: @escaping @MainActor () async -> Void) async throws {
            let begun = (time: ProcessInfo.processInfo.systemUptime, seen: app.photosSeenSelected)
            let changing = Task { await change() }
            var pressing: Task<Void, any Error>?
            var isOver = false
            let moment = Int.random(in: 0..<3, using: &random)
            if moment == 0, #available(macOS 27, *) {
                rightAfterChange(of: { model.selection }) {
                    if !isOver { pressing = Task.immediate { _ = try await press(atOnce: true) } }
                }
            } else if moment < 2 {
                onNextChange(of: { (model.folderContents?.source, model.selection) }) {
                    // Not if nothing changed, and something else does later.
                    if !isOver { pressing = Task.immediate { _ = try await press() } }
                }
            } else {
                for _ in 0..<Int.random(in: 0..<40, using: &random) { await Task.yield() }
                try await press()
            }
            await changing.value
            await app.settle()
            isOver = true
            try await pressing?.value
            if Bool.random(using: &random) { try await press(begun) }
        }

        for _ in 1...40 {
            switch Int.random(in: 0..<14, using: &random) {
            case 0...2 where app.largePhoto == nil && !model.isLeavingFolder && !browser.shown.isEmpty:
                let index = Int.random(in: 0..<browser.shown.count, using: &random)
                try await app.click(index, in: try app.grid(), Bool.random(using: &random) ? .command : [])
            case 3 where !model.isLeavingFolder && !model.selection.isEmpty:
                model.loupe == nil ? model.openLoupe() : model.closeLoupe()
                await app.settle()
            case 4:
                _ = try await app.giveKeyboard(to: try #require(Elsewhere.allCases.randomElement(using: &random)))
            case 5...8:
                // Go to Folder selects a photo there that I saw before.
                let folder = try #require(folders.randomElement(using: &random))
                // Not if all photos have left the folder.
                let photo = Bool.random(using: &random)
                    ? try browser.ids(in: folder).randomElement(using: &random).map(browser.item) : nil
                let cancels = Int.random(in: 0..<4, using: &random) == 0
                try await press {
                    let opening = Task { await model.selectFolder(folder.id, activating: photo) }
                    if cancels {
                        await Task.yield()
                        await model.cancelOrder()
                    }
                    await opening.value
                }
            case 9...10:
                // Hides the active photo, or brings all back.
                let labels: Set<ChidoriDomain.Label?> = Bool.random(using: &random) ? [nil, .red, .green] : [.yellow, .blue]
                let filter = MediaFilter(labels: model.isFiltering ? [] : labels)
                try await press {
                    model.setFilter(filter)
                    await model.waitForAnswer(to: model.filtering.request)
                }
            case 11...12 where !model.isLeavingFolder && model.selectedItemID != nil:
                // A check finds the active photo in another place, and perhaps its file under another item.
                let active = try #require(model.selectedItemID)
                let new = browser.shown.randomElement(using: &random).flatMap { $0 == active ? nil : $0 }
                if let new, Bool.random(using: &random) { try browser.report(new, for: active) }
                try browser.move(active, to: try #require(folders.randomElement(using: &random)))
                try await press { await model.refreshLibrary() }
            default:
                break
            }
            try await press()
            await app.settle()
            // A photo that a check has changed is refused once, and read again.
            var works = try await press()
            if !works {
                await app.settle()
                works = try await press()
            }
            let isAtPhotos = app.window.firstResponder === app.window || app.window.firstResponder is any PhotoKeyView
            #expect(
                works || !isAtPhotos || app.photosSeenSelected.isEmpty,
                "seed \(seed), key \(keyCount): the key does nothing, \(String(describing: model.labelError))")
        }
        #expect(changedCount >= 3, "\(changedCount) of \(keyCount) keys changed something")
    }
}

/// The same numbers for the same seed (SplitMix64).
private struct SeededKeys: RandomNumberGenerator {
    var state: UInt64

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
#endif
