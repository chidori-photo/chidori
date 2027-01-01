// Scenarios: features/browsing/filter-bar.feature
#if DEBUG
import AppKit
import SwiftUI
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

/// The whole app with 200 made-up photos. Every third one is red, and every tenth has
/// the keyword that is asked for.
@MainActor
private func openApp(
    size: NSSize = NSSize(width: 1_440, height: 850), model: AppModel = PreviewFixtures.makeModel()
) async throws -> HostedApp {
    let app = await HostedApp(model, size: size)
    try await app.showPhotos(200)
    model.probeFilter { filter, _ in
        Set((Int64(0)..<200).filter { number in
            (filter.labels.isEmpty || filter.labels.contains(number % 3 == 0 ? .red : nil))
                && (filter.keywordIDs.isEmpty || number % 10 == 0)
        }.map { $0 + 10_001 })
    }
    return app
}

@MainActor
private extension HostedApp {
    func filter(keywords: Set<Int64> = [], labels: Set<ChidoriDomain.Label?> = []) async {
        await model.filter(keywords: keywords, labels: labels)
        await settle()
    }

    func pressBackslash(in other: NSWindow? = nil) async throws {
        try await pressMenuKey("\\", code: 42, in: other)
    }

    /// Presses a key as macOS does: the menu gets it first.
    func pressMenuKey(
        _ key: String, code: UInt16, _ modifiers: NSEvent.ModifierFlags = [], in other: NSWindow? = nil
    ) async throws {
        let target = other ?? window
        let event = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: target.windowNumber, context: nil, characters: key,
            charactersIgnoringModifiers: key, isARepeat: false, keyCode: code))
        // The menu item looks at the app's current event. Taking one from the queue would
        // start the app, which ends the test process.
        NSApplication.shared.setValue(event, forKey: "currentEvent")
        defer { NSApplication.shared.setValue(nil, forKey: "currentEvent") }
        let menu = NSHostingMenu(rootView: GridMenuItems(model: model))
        menu.update()
        try #require(menu.performKeyEquivalent(with: event), "a menu item takes the key")
        await settle()
    }

    func backslashItem() throws -> NSMenuItem {
        let menu = NSHostingMenu(rootView: GridMenuItems(model: model))
        menu.update()
        return try #require(menu.items.first { $0.keyEquivalent == "\\" })
    }

    /// The submenu for color labels in the View menu, as macOS shows it now.
    func labelMenu() throws -> [NSMenuItem] {
        let menu = NSHostingMenu(rootView: GridMenuItems(model: model))
        menu.update()
        let submenu = try #require(menu.items.first { $0.title == "Filter by Color Label" }?.submenu)
        submenu.update()
        return submenu.items
    }

    func checkedLabels() throws -> [String] {
        try labelMenu().filter { $0.state == .on }.map(\.title)
    }

    func chooseInLabelMenu(_ title: String) async throws {
        let item = try #require(try labelMenu().first { $0.title == title }, "\(title)")
        #expect(NSApplication.shared.sendAction(try #require(item.action), to: item.target, from: item))
        await model.waitForFilter()
        await settle()
    }

    /// The menu for color labels in the bar. SwiftUI fills the real one only when it opens, so
    /// this makes a menu of the same view.
    func labelMenuInBar() throws -> [NSMenuItem] {
        let menu = NSHostingMenu(rootView: FilterLabelMenu(model: model, isShort: false))
        menu.update()
        let submenu = try #require(menu.items.first?.submenu)
        submenu.update()
        return submenu.items
    }

    func chooseInBar(_ title: String) async throws {
        let item = try #require(try labelMenuInBar().first { $0.title == title }, "\(title)")
        #expect(NSApplication.shared.sendAction(try #require(item.action), to: item.target, from: item))
        await model.waitForFilter()
        await settle()
    }

    /// The button in the bar that opens it. Its value says what is chosen.
    func labelButton() throws -> NSObject {
        try #require(try element("AXMenuButton", "Color labels"))
    }

    /// Whether the controls are there, in points above the photos.
    var showsControls: Bool { (try? buttons().keys.contains("Color labels")) == true }

    var numbers: [Int] { model.openContents?.snapshot.itemIDs.map { Int($0) - 10_001 } ?? [] }

    /// The number of the topmost photo that is at least half in view.
    func firstPhotoInView() throws -> Int {
        try numbers[photosInView().range.lowerBound]
    }
}

/// The names of the buttons that VoiceOver calls selected.
@MainActor
private func selectedButtons(in window: NSWindow) -> [String] {
    var names: [String] = []
    func collect(_ element: NSObject) {
        guard element.responds(to: NSSelectorFromString("accessibilityRole")) else { return }
        if element.value(forKey: "accessibilitySelected") as? Bool == true,
           element.value(forKey: "accessibilityRole") as? String == "AXButton" {
            names.append(["accessibilityLabel", "accessibilityTitle"].lazy
                .compactMap { element.value(forKey: $0) as? String }.first { !$0.isEmpty } ?? "")
        }
        (element.value(forKey: "accessibilityChildren") as? [NSObject] ?? []).forEach(collect)
    }
    window.contentView.map(collect)
    return names
}

extension WindowTests {
    @Test(arguments: [false, true])
    func aKeyShowsTheFilterBarAndHidesItAgain(isLoupe: Bool) async throws {
        let app = try await openApp()
        defer { app.close() }
        app.model.selectItem(10_002)
        if isLoupe { app.model.openLoupe() }
        await app.settle()
        func photosEnd() throws -> CGFloat {
            try isLoupe ? app.largePhotoFrame().maxY : app.uncoveredGridFrame().maxY
        }
        let end = try photosEnd()
        #expect(!app.showsControls)
        #expect(try app.backslashItem().title == "Show Filter Bar")
        #expect(try app.backslashItem().isEnabled)
        try await app.pressBackslash()
        #expect(app.showsControls)
        #expect(try app.backslashItem().title == "Hide Filter Bar")
        #expect(try photosEnd() <= app.window.contentLayoutRect.maxY - FilterBar.height)
        try await app.pressBackslash()
        #expect(!app.showsControls)
        #expect(try photosEnd() == end)
    }

    /// This fills the button in the window's toolbar.
    @Test func aFilterIsOnWithAndWithoutTheBar() async throws {
        let app = try await openApp()
        defer { app.close() }
        for showsBar in [false, true] {
            app.model.filtering.showsBar = showsBar
            #expect(!app.model.isFiltered, "the bar alone filters nothing")
            await app.filter(labels: [.red])
            #expect(app.model.isFiltered)
            await app.filter()
            #expect(!app.model.isFiltered)
        }
    }

    @Test func aBackslashIsTypedIntoATextAndDoesNothingInOtherWindows() async throws {
        let app = try await openApp()
        defer { app.close() }
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 200, height: 24))
        app.window.contentView?.addSubview(field)
        try #require(app.window.makeFirstResponder(field))
        try await app.pressBackslash()
        #expect(!app.model.filtering.showsBar)
        #expect(field.currentEditor()?.string == "\\")

        // The settings, a sheet, and the list for choosing keywords.
        let other = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 300, height: 100), styleMask: .titled, backing: .buffered, defer: false)
        other.isReleasedWhenClosed = false
        defer { other.close() }
        try await app.pressBackslash(in: other)
        #expect(!app.model.filtering.showsBar)
        let otherField = NSTextField(frame: NSRect(x: 0, y: 0, width: 200, height: 24))
        other.contentView?.addSubview(otherField)
        try #require(other.makeFirstResponder(otherField))
        try await app.pressBackslash(in: other)
        #expect(!app.model.filtering.showsBar)
        #expect(otherField.currentEditor()?.string == "\\")
    }

    @Test(arguments: [false, true])
    func thePhotosTakeTheKeyboardOfTheHiddenBar(isLoupe: Bool) async throws {
        let app = try await openApp()
        defer { app.close() }
        app.model.selectItem(10_002)
        if isLoupe { app.model.openLoupe() }
        try await app.pressBackslash()
        // SwiftUI has a view for each control that Tab goes to with Keyboard Navigation on,
        // but only once macOS has looked for the next one.
        func photos() throws -> NSView { try isLoupe ? #require(app.largePhoto) : app.grid() }
        app.window.makeFirstResponder(try photos())
        app.window.selectNextKeyView(nil)
        await app.settle()
        func all(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(all) }
        let content = try #require(app.window.contentView)
        var stop: NSView?
        for view in all(content) where stop == nil && "\(type(of: view))".contains("KeyViewProxy") {
            app.window.makeFirstResponder(view)
            await app.settle()
            if try app.focusedButtons().keys.contains("Keywords") { stop = view }
        }
        try #require(stop != nil)
        #expect(app.window.firstResponder === stop)
        try await app.pressBackslash()
        app.expectKeyboard(in: try photos())
    }

    /// Also in Loupe view and with the bar hidden.
    @Test(arguments: [false, true], [false, true])
    func anActiveFilterIsAlwaysVisibleAndEndsWithOneClick(showsBar: Bool, isLoupe: Bool) async throws {
        let app = try await openApp()
        defer { app.close() }
        app.model.filtering.showsBar = showsBar
        app.model.selectItem(10_001)
        if isLoupe { app.model.openLoupe() }
        await app.settle()
        #expect(try app.texts().contains("200 photos") == showsBar)
        await app.filter(labels: [.red])
        #expect(try app.texts().contains("67 of 200 photos"))
        // The bar shows it by its controls.
        #expect(try app.texts().contains("Filter: Red") == !showsBar)
        #expect(app.showsControls == showsBar)
        try await app.pressButton("Clear Filter")
        await app.model.waitForFilter()
        await app.settle()
        #expect(app.numbers.count == 200)
        #expect(try !app.texts().contains { $0.contains("67 of") })
        #expect(app.model.showsFilterRow == showsBar)
    }

    @Test func theBarChoosesLabelsAndRemovesKeywords() async throws {
        let app = try await openApp()
        defer { app.close() }
        try await app.pressBackslash()
        let places = try app.buttons().filter { ["Color labels", "Rating", "Keywords"].contains($0.key) }
        #expect(places.count == 3)
        func expectSamePlaces() throws {
            for (name, frame) in places { #expect(try app.buttons()[name] == frame, "\(name)") }
        }
        try await app.chooseInBar("Red label")
        #expect(app.model.filtering.chosen == MediaFilter(labels: [.red]))
        #expect(app.numbers.count == 67)
        try expectSamePlaces()
        try await app.chooseInBar("No label")
        try expectSamePlaces()
        try await app.chooseInBar("Red label")
        #expect(app.model.filtering.chosen == MediaFilter(labels: [nil]))
        try expectSamePlaces()

        // Italy, Rome in it, and Family are in the made-up library.
        let tree = try #require(app.model.environment).photoKeywords.all()
        await app.filter(keywords: Set(tree.keywords.map(\.id)), labels: [.red, .blue])
        try await app.pressButton("Remove Italy > Rome from the filter")
        #expect(app.model.filtering.chosen.keywordIDs.count == 2)
        #expect(try !app.buttons().keys.contains("Remove Italy > Rome from the filter"))
        #expect(try app.buttons().keys.contains("Remove Family from the filter"))
        await app.model.waitForFilter()
        await app.settle()
        try expectSamePlaces()

        // Only the labels go.
        try await app.chooseInBar("Any label")
        #expect(app.model.filtering.chosen.labels.isEmpty)
        #expect(app.model.filtering.chosen.keywordIDs.count == 2)
    }

    /// Only the space for it is fixed, so the longest title needs room in it.
    @Test(arguments: [false, true])
    func everyChoiceOfLabelsFitsIntoTheBar(isShort: Bool) throws {
        let model = PreviewFixtures.makeModel()
        for labels in [[]] + ColorLabelText.choices.map({ [$0] }) + [Set(ColorLabelText.choices)] {
            model.filtering.chosen.labels = labels
            let control = FilterLabelMenu(model: model, isShort: isShort)
            let needed = NSHostingView(
                rootView: control.menu.fixedSize().controlSize(.small).font(.role(.explanation))).fittingSize.width
            #expect(needed > 20 && needed <= control.width, "\(labels): \(needed)")
        }
    }

    @Test(arguments: [false, true])
    func theMenuAndTheBarChooseTheSameLabels(isLoupe: Bool) async throws {
        let app = try await openApp()
        defer { app.close() }
        app.model.selectItem(10_001)
        if isLoupe { app.model.openLoupe() }
        try await app.pressBackslash()
        /// The labels that the bar and the menu both call chosen.
        func chosen() throws -> [String] {
            let checked = try app.checkedLabels()
            #expect(try app.labelButton().value(forKey: "accessibilityValue") as? String
                == (checked.isEmpty ? "Any label" : checked.joined(separator: " or ")))
            #expect(try app.labelMenuInBar().filter { $0.state == .on }.map(\.title)
                == (checked.isEmpty ? ["Any label"] : checked))
            return checked
        }
        let labels = ["No label", "Red label", "Yellow label", "Green label", "Blue label", "Purple label"]
        #expect(try app.labelMenu().map(\.title) == labels)
        #expect(try app.labelMenuInBar().map { $0.isSeparatorItem ? "-" : $0.title } == labels + ["-", "Any label"])
        #expect(try chosen() == [])

        try await app.chooseInLabelMenu("Red label")
        #expect(app.numbers.count == 67)
        #expect(try chosen() == ["Red label"])
        try await app.chooseInBar("Purple label")
        #expect(try chosen() == ["Red label", "Purple label"])
        try await app.chooseInLabelMenu("No label")
        #expect(app.model.filtering.chosen == MediaFilter(labels: [nil, .red, .purple]))
        #expect(app.numbers.count == 200)
        #expect(try chosen() == ["No label", "Red label", "Purple label"])
        // Choosing one again takes it away.
        try await app.chooseInBar("Purple label")
        try await app.chooseInLabelMenu("Red label")
        #expect(try chosen() == ["No label"])
        #expect(app.numbers.count == 133)

        try await app.choose("Clear Filter")
        await app.model.waitForFilter()
        await app.settle()
        #expect(try chosen() == [])
        #expect(app.numbers.count == 200)
        #expect((app.largePhoto != nil) == isLoupe)
    }

    /// The row in its place names the filter, as after Show Only Photos with a keyword.
    @Test func aLabelFromTheMenuLeavesTheBarHiddenAndTheKeywordsChosen() async throws {
        let app = try await openApp()
        defer { app.close() }
        await app.model.readKeywordTree()
        let family = try #require(app.model.keywordTree?.keywords.first { $0.name.text == "Family" })
        await app.filter(keywords: [family.id])
        try await app.chooseInLabelMenu("Red label")
        try await app.chooseInLabelMenu("No label")
        #expect(app.model.filtering.chosen == MediaFilter(keywordIDs: [family.id], labels: [nil, .red]))
        #expect(!app.showsControls)
        #expect(try app.texts().contains("Filter: Family, No label or Red"))
    }

    @Test func withoutAnOpenFolderTheMenuIsAsDisabledAsTheBar() async throws {
        let app = try await openApp()
        defer { app.close() }
        try await app.pressBackslash()
        #expect(try app.labelMenu().map(\.isEnabled) == Array(repeating: true, count: 6))
        #expect(try app.labelButton().value(forKey: "accessibilityEnabled") as? Bool == true)
        app.model.selectedSource = nil
        await app.settle()
        #expect(try app.labelButton().value(forKey: "accessibilityEnabled") as? Bool == false)
        // SwiftUI leaves the submenu itself enabled, so it can still be read.
        #expect(try app.labelMenu().map(\.isEnabled) == Array(repeating: false, count: 6))
    }

    /// With and without the panel on the right, next to the widest sidebar, and with the
    /// widest numbers of a library.
    @Test(arguments: [false, true])
    func theBarFitsIntoTheSmallestWindow(showsPanel: Bool) async throws {
        let app = try await openApp(size: HostedApp.smallest)
        defer { app.close() }
        app.model.filtering.showsBar = true
        if showsPanel {
            app.model.toggleRightPanel()
            await waitUntil { (try? app.gridFrame().maxX) == HostedApp.smallest.width - 241 }
        }
        let tree = try #require(app.model.environment).photoKeywords.all()
        await app.model.readKeywordTree()
        await app.model.filter(
            keywords: Set(tree.keywords.map(\.id)), labels: [.red, .blue], rating: .atLeast(.four))
        await app.settle()
        try app.splitView().setPosition(1_000, ofDividerAt: 0)
        await app.settle()
        // It came after the folder was opened, so it covers a part of the first row.
        try await app.scrollGrid(toEnd: false)
        let area = try app.uncoveredGridFrame()
        #expect(area.width >= 410)
        #expect(app.model.gridRow.columns >= 2)
        #expect(try app.showsFullRow())
        #expect(app.filmstrip != nil || NSScroller.preferredScrollerStyle == .legacy, "it still has room")
        let bar = try app.buttons().filter { app.window.convertFromScreen($0.value).minY >= area.maxY - 1 && app.window.convertFromScreen($0.value).maxY <= area.maxY + FilterBar.height }
            .mapValues { app.window.convertFromScreen($0) }
        #expect(Set(bar.keys).isSuperset(of: [
            "Color labels", "Rating", "Keywords", "3 keywords", "Update Photos", "Clear Filter",
        ]))
        let frames = Array(bar)
        for (index, one) in frames.enumerated() {
            #expect(one.value.minX >= area.minX && one.value.maxX <= area.maxX, "\(one.key)")
            for other in frames[..<index] {
                #expect(!one.value.insetBy(dx: 1, dy: 1).intersects(other.value), "\(one.key) and \(other.key)")
            }
        }
        // The number of photos lies between the keywords and the button.
        let count = try #require(try app.controls(["AXStaticText"]) {
            $0.value(forKey: "accessibilityValue") as? String ?? ""
        }["7 of 200 photos"])
        let place = app.window.convertFromScreen(count)
        #expect(place.minX >= (try #require(bar["3 keywords"])).maxX)
        #expect(place.maxX <= (try #require(bar["Update Photos"])).minX)
    }

    @Test func aFullRowStaysWithTheBarAndManyMessages() async throws {
        let model = PreviewFixtures.makeFailedFoldersModel(failure: .timedOut)
        model.labelError = .failed
        model.sortError = .notChanged(.sorting)
        model.indexingError = .failed
        model.rescanError = .volumeDisconnected
        model.mediaActionError = .fileNotFound
        model.filtering.showsBar = true
        let app = await HostedApp(model)
        defer { app.close() }
        #expect(app.showsControls)
        // Among them those with the highest rows.
        for (showsPanel, widths) in [(false, [960.0, 980, 1_180]), (true, [960, 1_001, 1_060])] {
            model.showsRightPanel = showsPanel
            for width in widths {
                await app.resize(to: NSSize(width: width, height: HostedApp.smallest.height))
                #expect(try app.showsFullRow(), "\(width), panel: \(showsPanel)")
            }
        }
    }

    @Test func withoutAResultTheWindowSaysHowToSeePhotosAgain() async throws {
        let app = try await openApp()
        defer { app.close() }
        app.model.selectItem(10_020)
        app.model.probeFilter { _, _ in [] }
        await app.filter(labels: [.purple])
        #expect(try app.texts().contains(FilterText.nothingFound))
        #expect(try !app.texts().contains(FilterText.mayLackPhotos))
        #expect(app.filmstrip == nil)
        app.model.clearFilter()
        await app.model.waitForFilter()
        await app.settle()
        #expect(app.numbers.count == 200)
        app.expectKeyboard(in: try app.grid(), "The keys work again.")
    }

    @Test func aFilterInAPartlyIndexedFolderSaysThatPhotosMayBeLacking() async throws {
        let app = await HostedApp(PreviewFixtures.makeModel(selection: .videos), size: NSSize(width: 1_000, height: 700))
        defer { app.close() }
        #expect(try !app.texts().contains(FilterText.mayLackPhotos))
        // Photos of a subfolder, although this folder isn't completely indexed.
        let contents = try #require(app.model.folderContents)
        app.model.setFolderContents(OpenFolderContents(
            folder: try #require(contents.folder), snapshot: try MediaIDSnapshot(folderID: try #require(contents.folder).id, itemIDs: [1, 2]),
            loadedItems: LoadedMediaItems()))
        app.model.probeFilter { _, _ in [] }
        await app.filter(labels: [.red])
        var texts: [String] = []
        _ = try app.controls(["AXStaticText"]) { text in
            texts.append(text.value(forKey: "accessibilityValue") as? String ?? "")
            return ""
        }
        #expect(texts.contains(FilterText.nothingFound))
        #expect(texts.filter { $0 == "Note: \(FilterText.mayLackPhotos)" }.count == 1)

        // In this folder it stays away until there is another filter.
        let folderID = try #require(contents.folder).id
        app.model.filtering.dismissedWarnings.insert(folderID)
        await app.settle()
        #expect(try !app.textFrames().keys.contains("Note: \(FilterText.mayLackPhotos)"))
        await app.filter(labels: [.red])
        #expect(app.model.filtering.dismissedWarnings == [folderID])
        await app.filter(labels: [.blue])
        #expect(try app.textFrames().keys.contains("Note: \(FilterText.mayLackPhotos)"))
    }

    /// The photos of the filter stay until all others are there.
    @Test func theHiddenBarNamesTheFilterUntilItIsGone() async throws {
        let app = try await openApp()
        defer { app.close() }
        await app.filter(labels: [.red])
        // As right after Clear Filter, before the answer.
        app.model.filtering.chosen = MediaFilter()
        await app.settle()
        #expect(app.numbers.count == 67)
        #expect(try app.texts().contains("Filter: Red"))
        #expect(try app.texts().contains(FilterText.looking))
    }

    @Test func aFailedFilterOffersToTryAgain() async throws {
        let app = try await openApp()
        defer { app.close() }
        let probe = app.model.probeFilter { _, _ in [10_001] }
        probe.setFails(true)
        let announcements = RecordedAnnouncements()
        defer { announcements.stop() }
        await app.filter(labels: [.red])
        #expect(try app.texts().contains("Problem: \(FilterText.failed)"))
        #expect(await announcements.said(in: app) == ["Problem: \(FilterText.failed)"])
        #expect(app.numbers.count == 200)
        probe.setFails(false)
        try await app.pressButton("Try Again to Filter the Photos")
        await app.model.waitForFilter()
        await app.settle()
        #expect(app.numbers == [0])
        #expect(try !app.texts().contains("Problem: \(FilterText.failed)"))
    }

    // MARK: - Scrolling

    @Test func theActivePhotoStaysInViewWithAndWithoutTheFilter() async throws {
        let app = try await openApp()
        defer { app.close() }
        app.model.selectItem(10_001 + 150)
        await app.settle()
        try #require(try app.showsWholeCell(ofItem: 150))
        await app.filter(labels: [.red])
        #expect(app.numbers[50] == 150)
        #expect(try app.showsWholeCell(ofItem: 50))
        let filmstrip = try #require(app.filmstrip)
        func isInFilmstrip(_ index: Int) throws -> Bool {
            try filmstrip.convert(filmstrip.visibleRect, to: nil).contains(app.cellFrame(ofItem: index, in: filmstrip))
        }
        #expect(try isInFilmstrip(50))
        app.model.clearFilter()
        await app.model.waitForFilter()
        await app.settle()
        #expect(try app.showsWholeCell(ofItem: 150))
        #expect(try isInFilmstrip(150))
    }

    @Test func aFilterGoesToTheActivePhotoThatIScrolledAwayFrom() async throws {
        let app = try await openApp()
        defer { app.close() }
        app.model.selectItem(10_001)
        await app.settle()
        try app.scrollGrid(to: 4_000)
        await app.settle()
        try #require(try !app.showsWholeCell(ofItem: 0))
        await app.filter(labels: [.red])
        #expect(try app.showsWholeCell(ofItem: 0))
    }

    @Test func withoutASelectionTheSamePartOfTheFolderStaysInView() async throws {
        let app = try await openApp()
        defer { app.close() }
        try app.scrollGrid(to: 1_330)
        await app.settle()
        let first = try app.firstPhotoInView()
        try #require(first > 20)
        await app.filter(labels: [.red])
        #expect(try (first..<first + 3).contains(app.firstPhotoInView()))
        #expect(app.model.selection.isEmpty)
    }

    /// Update after a label must not make the photos jump.
    @Test func aPhotoThatDisappearsMovesNoneBeforeIt() async throws {
        let app = try await openApp()
        defer { app.close() }
        await app.filter(labels: [nil])
        // The first row in view begins right below the filter row.
        try app.scrollGrid(to: 1_330 - FilterBar.height)
        await app.settle()
        let before = try app.photosInView()
        // Not in the middle, where the active photo would be shown after a jump.
        let index = before.range.lowerBound + 1
        let photo = app.numbers[index]
        let next = app.numbers[index + 1]
        try await app.click(index, in: app.grid())
        let place = try app.photosInView()
        try #require(place == before)
        app.model.probeFilter { _, _ in
            Set((Int64(0)..<200).filter { $0 % 3 != 0 && $0 != Int64(photo) }.map { $0 + 10_001 })
        }
        await app.model.updateFilteredPhotos()
        await app.settle()
        #expect(app.model.selectedItemID == Int64(next) + 10_001)
        #expect(try app.photosInView().range.lowerBound == before.range.lowerBound)
        #expect(try app.photosInView().distance == before.distance)
    }

    // MARK: - Choosing keywords

    @Test func aKeyOpensTheListOfKeywords() async throws {
        let app = try await openApp()
        defer { app.close() }
        try await app.choose("Filter by Keyword…")
        #expect(app.showsControls)
        #expect(app.model.filtering.isChoosingKeywords)
        // Hiding the bar closes it.
        app.model.toggleFilterBar()
        #expect(!app.model.filtering.isChoosingKeywords)
    }

    @Test func theKeyForKeywordsWorksOnlyInTheLibrary() async throws {
        let app = try await openApp()
        defer { app.close() }
        // A sheet or the settings.
        let other = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 300, height: 100), styleMask: .titled, backing: .buffered, defer: false)
        other.isReleasedWhenClosed = false
        defer { other.close() }
        try await app.pressMenuKey("f", code: 3, .command, in: other)
        #expect(!app.model.filtering.isChoosingKeywords)
        #expect(!app.model.filtering.showsBar)
        // Also while I type there.
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 200, height: 24))
        app.window.contentView?.addSubview(field)
        try #require(app.window.makeFirstResponder(field))
        try await app.pressMenuKey("f", code: 3, .command)
        #expect(app.model.filtering.isChoosingKeywords)
    }

    @Test func theFilterListSaysWhenKeywordsCouldNotBeRead() async throws {
        let (model, probe) = try makeKeywordModel()
        probe.setTreeFails(true)
        let list = OffscreenWindow(FilterKeywordList(model: model), width: 300, height: 200)
        defer { list.close() }
        await waitUntil {
            list.spokenNames(.staticText).contains("Couldn't read the keywords. Close this list and open it again.")
        }
        #expect(model.keywordList.couldNotRead)
        // As the message says: closing the list and opening it again.
        list.close()
        probe.setTreeFails(false)
        let again = OffscreenWindow(FilterKeywordList(model: model), width: 300, height: 200)
        defer { again.close() }
        await waitUntil { model.keywordTree != nil }
        #expect(!model.keywordList.couldNotRead)
    }

    @Test func keywordsAreChosenByTyping() async throws {
        let model = PreviewFixtures.makeModel()
        model.probeFilter { _, _ in [] }
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 300, height: 400), styleMask: .titled,
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        describeScrolledContent()
        window.contentView = NSHostingView(
            rootView: FilterKeywordList(model: model).environment(\.accessibilityEnabled, true))
        func type(_ text: String, code: UInt16 = 0, until condition: @escaping @MainActor () -> Bool) async throws {
            let event = try #require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                context: nil, characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: code))
            window.sendEvent(event)
            await waitUntil {
                window.layoutIfNeeded()
                return condition()
            }
        }
        await waitUntil {
            window.layoutIfNeeded()
            return window.firstResponder is NSText && model.keywordTree != nil
        }
        let tree = try #require(model.keywordTree)
        func chosen() -> Set<String> {
            Set(model.filtering.chosen.keywordIDs.map { FilterText.keyword($0, in: tree) })
        }
        /// What Return would choose.
        func next() -> [String] { selectedButtons(in: window) }
        func isEmpty() -> Bool { (window.firstResponder as? NSText)?.string.isEmpty == true }
        let (down, enter) = (HostedApp.Key.down, HostedApp.Key.returnKey)
        // Family and Italy > Rome have an "m" in their name.
        try await type("m") { next() == ["Family"] }
        try await type(down.characters, code: down.code) { next() == ["Italy > Rome"] }
        try await type(enter.characters, code: enter.code) { chosen() == ["Italy > Rome"] && isEmpty() }
        // The next one can be typed at once.
        try await type("m") { next() == ["Family"] }
        try await type(enter.characters, code: enter.code) { chosen() == ["Italy > Rome", "Family"] }
    }
}
#endif
