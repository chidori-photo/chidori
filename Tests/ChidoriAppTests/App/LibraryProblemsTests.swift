// Rule: Problems of the library stand in the details in features/browsing/library-window.feature.
#if DEBUG
import AppKit
import SwiftUI
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

private func problems(_ folderCount: Int, _ conflicts: [NameConflict] = [], backups: String? = nil) throws -> LibraryProblems {
    let coverage = try IndexCoverage(
        rootID: 1, indexedFolderCount: 1, indexingFolderCount: 0, staleFolderCount: 0,
        notIndexedFolderCount: folderCount, activeJob: nil,
        failedFolders: PreviewFixtures.failedFolders(count: folderCount), nameConflicts: conflicts)
    return LibraryProblems(coverage: coverage, backups: backups)
}

@MainActor
@Test func theNumberCountsEveryProblem() throws {
    #expect(LibraryProblems(coverage: nil, backups: nil).badge == nil)
    #expect(try problems(0).badge == nil)
    #expect(try problems(0).summary == nil)
    #expect(try problems(1).badge == "1")
    #expect(try problems(1).summary == "1 folder couldn't be read")
    let all = try problems(300, PreviewFixtures.nameConflicts(), backups: "There is no backup.")
    #expect(all.badge == "304")
    #expect(all.summary
        == "Backups need attention · 300 folders couldn't be read · 3 names exist in two spellings")
    #expect(try problems(999).badge == "999")
    #expect(try problems(1_000).badge == "999+", "no wider than the toolbar has room for")
}

/// The symbols before the number, as they are drawn.
@MainActor
@Test func theTriangleStaysWhileTheNumberChanges() throws {
    func start(_ count: String?, part: Double = 0.5) throws -> Data {
        let image = try #require(ImageRenderer(content: LibraryDetailsSymbol(isWorking: false, problemCount: count)).cgImage)
        let width = Double(image.width) * part
        let symbols = try #require(image.cropping(to: CGRect(x: 0, y: 0, width: width.rounded(), height: Double(image.height))))
        return try #require(NSBitmapImageRep(cgImage: symbols).tiffRepresentation)
    }
    let one = try start("1")
    #expect(try start("300") == one)
    #expect(try start("999+") == one)
    // The list alone, before the first problem comes and with it.
    #expect(try start(nil, part: 0.25) == start("1", part: 0.25))
    #expect(try start(nil) != one, "without a triangle")
}

@MainActor
private func detailsWindow(_ model: AppModel, onShow: @escaping (Int64) -> Void = { _ in }) throws -> OffscreenWindow {
    OffscreenWindow(LibraryDetails(model: model, snapshot: try #require(model.currentSnapshot), onShowFolder: onShow))
}

@MainActor
@Test func theDetailsBeginWithTheProblems() throws {
    let model = PreviewFixtures.makeFailedFoldersModel(nameConflicts: PreviewFixtures.nameConflicts())
    model.catalogBackupStatus = PreviewFixtures.overdueCatalogBackupStatus
    let window = try detailsWindow(model)
    defer { window.close() }
    let texts = window.spokenNames(.staticText)
    let notice = try #require(model.catalogBackupNotice)
    let places = try ["Problems", "Problem: \(notice)", "2 folders couldn't be read", "3 names exist in two spellings", try #require(model.libraryStatus).text]
        .map { try #require(texts.firstIndex(of: $0), "\($0) in \(texts)") }
    #expect(places == places.sorted())
    #expect(places.first == 0)
    #expect(window.spokenNames(.button).contains("Back Up Now"))
    #expect(window.spokenNames(.button).contains("Retry Failed Folders"))

    let fine = try detailsWindow(PreviewFixtures.makeModel())
    defer { fine.close() }
    #expect(!fine.spokenNames(.staticText).contains("Problems"))
}

/// As above the photos: no gray button that needs another line.
@MainActor
@Test func theDetailsSayWhenIAgainCanTry() throws {
    let model = PreviewFixtures.makeFailedFoldersModel()
    model.isIndexing = true
    let window = try detailsWindow(model)
    defer { window.close() }
    #expect(window.spokenNames(.staticText).contains("You can try again once indexing is done."))
    #expect(!window.spokenNames(.button).contains("Retry Failed Folders"))
    model.isIndexing = false
    #expect(!window.spokenNames(.staticText).contains("You can try again once indexing is done."))
    #expect(window.spokenNames(.button).contains("Retry Failed Folders"))
}

@MainActor
private func all<V: NSView>(_ type: V.Type, in view: NSView?) -> [V] {
    guard let view else { return [] }
    return (view as? V).map { [$0] } ?? view.subviews.flatMap { all(type, in: $0) }
}

/// A list in a window that is never shown, with the buttons that are drawn in its rows.
@MainActor
final class OffscreenRows {
    let window: PretendWindow

    init(_ view: some View) {
        window = PretendWindow(
            contentRect: NSRect(x: 0, y: 0, width: 560, height: 300), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        describeScrolledContent()
        window.contentView = NSHostingView(rootView: view.environment(\.accessibilityEnabled, true))
        window.layoutIfNeeded()
        // Otherwise the first click would only bring it to the front.
        window.openForSheets()
        window.isInFront = true
    }

    func close() { window.close() }

    /// The middle of each button in a row, from left to right. SwiftUI draws them itself and has a
    /// view only for the frame around the one with the keyboard.
    func buttons(inRow row: Int) throws -> [NSPoint] {
        func frames(_ view: NSView) -> [NSRect] {
            ("\(type(of: view))" == "_FocusRingView" ? [view.convert(view.bounds, to: nil)] : [])
                + view.subviews.flatMap(frames)
        }
        let list = try #require(all(NSTableView.self, in: window.contentView).first)
        return frames(try #require(list.rowView(atRow: row, makeIfNecessary: true)))
            .map { NSPoint(x: $0.midX, y: $0.midY) }.sorted { $0.x < $1.x }
    }

    func click(_ point: NSPoint) throws {
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            window.sendEvent(try #require(NSEvent.mouseEvent(
                with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1,
                pressure: type == .leftMouseUp ? 0 : 1)))
        }
    }
}

extension NSWindow {
    /// Chooses an action of a row in the window's list, as VoiceOver does.
    func perform(_ action: String, inRow row: Int, named label: String) throws {
        // A table answers through the older attributes, and what SwiftUI puts into it through
        // properties.
        func search(_ element: NSObject) -> NSObject? {
            func value(_ attribute: NSAccessibility.Attribute, _ property: String) -> Any? {
                element is NSView || !element.responds(to: #selector(NSObject.accessibilityIsIgnored))
                    ? element.responds(to: Selector((property))) ? element.value(forKey: property) : nil
                    : element.accessibilityAttributeValue(attribute)
            }
            if value(.description, "accessibilityLabel") as? String == label,
               element.responds(to: Selector(("accessibilityCustomActions"))) { return element }
            return (value(.children, "accessibilityChildren") as? [NSObject] ?? []).lazy.compactMap(search).first
        }
        let list = try #require(all(NSTableView.self, in: contentView).first)
        let rows = try #require(list.accessibilityAttributeValue(.rows) as? [NSObject])
        let element = try #require(search(rows[row]), "\(label)")
        let actions = try #require(element.value(forKey: "accessibilityCustomActions") as? [NSAccessibilityCustomAction])
        let chosen = try #require(actions.first { $0.name == action }, "\(action) in \(actions.map(\.name))")
        #expect(chosen.handler?() == true)
    }
}

extension WindowTests {
    /// Here and in every other folder, only the button at the end of the toolbar says so.
    @Test func aProblemElsewhereIsOnlyInTheToolbar() async throws {
        let model = PreviewFixtures.makeModel()
        let app = await HostedApp(model)
        defer { app.close() }
        let frames = try app.buttons()
        let grid = try app.gridFrame()
        let photo = try app.cellFrame(ofItem: 0)
        func detailsValue() throws -> String {
            var found = ""
            _ = try app.controls(["AXButton", "AXPopUpButton", "AXMenuButton"]) { button in
                if button.value(forKey: "accessibilityLabel") as? String == "Index Details" {
                    found = button.value(forKey: "accessibilityValue") as? String ?? ""
                }
                return ""
            }
            return found
        }
        let status = try #require(model.libraryStatus).text
        #expect(try detailsValue() == status)
        for count in [1, 9, 10, 300, 1_234, 1, 0] {
            let failed = PreviewFixtures.makeFailedFoldersModel(folderCount: count)
            model.currentSnapshot = failed.currentSnapshot
            model.libraryState = failed.libraryState
            await app.settle()
            #expect(app.messageArea == nil, "\(count)")
            #expect(try app.gridFrame() == grid)
            #expect(try app.cellFrame(ofItem: 0) == photo, "\(count)")
            let details = try #require(try app.buttons()["Index Details"])
            #expect(details == frames["Index Details"], "\(count)")
            #expect(try app.buttons()["More Index Actions"]?.maxX == frames["More Index Actions"]?.maxX, "\(count)")
            let words = count == 0 ? nil : LibrarySummaryText.failedFoldersText(count: count)
            #expect(try detailsValue() == [words, model.libraryStatus?.text].compactMap(\.self).joined(separator: ". "))
        }
    }

    /// The message is in the window below them, which could get the key too.
    @Test func escapeClosesTheDetailsBeforeItDismissesAMessage() async throws {
        let model = PreviewFixtures.makeFailedFoldersModel()
        model.labelError = .failed
        let app = await HostedApp(model, size: NSSize(width: 1_200, height: 850))
        defer { app.close() }
        app.window.openForSheets()
        model.problems.showDetails()
        await waitUntil { app.window.childWindows?.isEmpty == false }
        await app.settle()
        let popover = try #require(app.window.childWindows?.first)
        let escape = try app.keyEvent(.escape)
        if !popover.performKeyEquivalent(with: escape) {
            popover.sendEvent(escape)
        }
        await app.settle()
        #expect(model.problems.detailsRequest == nil)
        #expect(model.labelError != nil)
    }

    /// The first problem is chosen with an arrow key, without Tab.
    @Test(arguments: [300, 10_000])
    func manyProblemsWithTheKeyboard(count: Int) async throws {
        let model = PreviewFixtures.makeFailedFoldersModel(folderCount: count)
        try #require(model.libraryProblems(in: model.currentSnapshot).count == count)
        let app = await HostedApp(model, size: NSSize(width: 1_200, height: 850))
        defer { app.close() }
        app.window.openForSheets()
        model.problems.showDetails()
        await waitUntil { app.window.childWindows?.isEmpty == false }
        await app.settle()
        let popover = try #require(app.window.childWindows?.first)
        let list = try #require(all(NSTableView.self, in: popover.contentView).first)
        #expect(list.numberOfRows == count)
        #expect(all(NSTableRowView.self, in: list).count < 30, "only what is in view, not all of them")
        await waitUntil { popover.firstResponder === list }
        func press(_ key: HostedApp.Key) async throws {
            let event = try app.keyEvent(key)
            if !popover.performKeyEquivalent(with: event) {
                popover.sendEvent(event)
            }
            await waitUntilMainThreadIsIdle()
        }
        try await press(.down)
        #expect(list.selectedRow == 0)
        list.selectRowIndexes([count - 1], byExtendingSelection: false)
        list.scrollRowToVisible(count - 1)
        await waitUntilMainThreadIsIdle()
        #expect(list.rows(in: list.visibleRect).contains(count - 1))
        #expect(all(NSTableRowView.self, in: list).count < 30, "the others are gone again")
        #expect(popover.frame.height < 700, "\(popover.frame.height)")
    }

    /// As the mouse does it, and as VoiceOver does, for which a row is one element.
    @Test func eachRowShowsItsFolderAndTriesItAgain() async throws {
        let folders = PreviewFixtures.failedFolders(count: 3)
        var done: [String] = []
        let app = OffscreenRows(FailedFoldersView(
            folders: folders, chance: .now, canRetry: true,
            onShow: { done.append("show \($0)") }, onRetry: { done.append("try \($0)") }, onRetryAll: {}))
        defer { app.close() }
        await waitUntilMainThreadIsIdle()
        for (row, folder) in folders.enumerated() {
            let buttons = try app.buttons(inRow: row)
            try #require(buttons.count == 2)
            for (button, expected) in zip(buttons, ["show \(folder.id)", "try \(folder.id)"]) {
                done = []
                try app.click(button)
                await waitUntilMainThreadIsIdle()
                #expect(done == [expected], "with the mouse")
            }
            for (action, expected) in [("Show Folder", "show \(folder.id)"), ("Try Again", "try \(folder.id)")] {
                done = []
                try app.window.perform(action, inRow: row, named: LibrarySummaryText.failedFolderLabel(folder))
                #expect(done == [expected], "with VoiceOver")
            }
        }
    }

    /// The menu bar is all there is of chidori then.
    @Test(arguments: [false, true])
    func theDetailsOpenFromTheMenuAlsoWithoutTheWindow(hidesToolbar: Bool) async throws {
        let model = PreviewFixtures.makeFailedFoldersModel()
        let app = await HostedApp(model, size: NSSize(width: 1_200, height: 850))
        defer { app.close() }
        if hidesToolbar {
            app.window.toggleToolbarShown(nil)
            await app.settle()
        }
        app.closeForGood()
        await waitUntilMainThreadIsIdle()
        try #require(model.isWindowClosed)
        var openedCount = 0
        chooseItem("Index Details", in: LibraryMenuItems(model: model, showWindow: { openedCount += 1 }))
        try #require(openedCount == 1)

        await app.reopen()
        app.window.openForSheets()
        await waitUntil { app.window.childWindows?.isEmpty == false }
        #expect(app.window.childWindows?.count == 1)
        #expect(app.window.toolbar?.isVisible == true)

        chooseItem("Index Details", in: LibraryMenuItems(model: model, showWindow: { openedCount += 1 }))
        #expect(openedCount == 1, "the window is there")
    }

    /// Also if they could never open, such as in full screen. No test can have that, but a toolbar
    /// that is hidden does the same.
    @Test(arguments: [true, false])
    func theDetailsStayClosedWhenTheWindowComesBack(couldOpen: Bool) async throws {
        let model = PreviewFixtures.makeFailedFoldersModel()
        let app = await HostedApp(model, size: NSSize(width: 1_200, height: 850))
        defer { app.close() }
        app.window.openForSheets()
        if couldOpen {
            model.showDetails()
            await waitUntil { app.window.childWindows?.isEmpty == false }
        } else {
            app.window.toggleToolbarShown(nil)
            await app.settle()
            model.problems.showDetails()
            await app.settle()
        }
        try #require((app.window.childWindows?.isEmpty == false) == couldOpen)
        app.closeForGood()
        await waitUntilMainThreadIsIdle()
        try #require(model.isWindowClosed)

        await app.reopen()
        app.window.openForSheets()
        await app.settle()
        #expect(app.window.childWindows?.isEmpty != false)
        #expect(app.window.toolbar?.isVisible == couldOpen)

        model.showDetails()
        try #require(app.window.toolbar?.isVisible == true)
        await waitUntil { app.window.childWindows?.isEmpty == false }
        #expect(app.window.childWindows?.count == 1, "I can still open them")
    }

    /// As after View > Hide Toolbar. The popover hangs on the button in it.
    @Test func theDetailsBringTheToolbarBack() async throws {
        let model = PreviewFixtures.makeFailedFoldersModel()
        let app = await HostedApp(model, size: NSSize(width: 1_200, height: 850))
        defer { app.close() }
        app.window.openForSheets()
        app.window.toggleToolbarShown(nil)
        await app.settle()
        try #require(app.window.toolbar?.isVisible == false)
        chooseItem("Index Details", in: LibraryMenuItems(model: model))
        try #require(app.window.toolbar?.isVisible == true)
        await waitUntil { app.window.childWindows?.isEmpty == false }
        #expect(app.window.childWindows?.count == 1)
    }

    /// Once each, also if one is solved at the moment when another comes, or the same fails again.
    @Test func voiceOverSaysEachNewFailureOnce() async throws {
        let model = PreviewFixtures.makeModel()
        let app = await HostedApp(model)
        defer { app.close() }
        let announcements = RecordedAnnouncements()
        defer { announcements.stop() }
        _ = await announcements.said(in: app)
        func show(_ folders: [Folder]) throws {
            let old = try #require(model.currentSnapshot)
            let coverage = try IndexCoverage(
                rootID: 1, indexedFolderCount: 1, indexingFolderCount: 0, staleFolderCount: 0,
                notIndexedFolderCount: 5, activeJob: nil, failedFolders: folders)
            let new = LibrarySnapshot(rootFolder: old.rootFolder, coverage: coverage, volumeStatus: old.volumeStatus)
            model.currentSnapshot = new
            model.libraryState = .ready(new)
        }
        let folders = PreviewFixtures.failedFolders(count: 3)
        try show([folders[0]])
        #expect(await announcements.said(in: app) == ["Problem: 1 folder couldn't be read"])
        try show([folders[1]])
        #expect(await announcements.said(in: app) == ["Problem: 1 folder couldn't be read"])
        model.problems.update(failureTimes: [folders[1].id: 100], message: nil)
        #expect(await announcements.said(in: app) == ["Problem: 1 folder couldn't be read"])
        try show(folders)
        #expect(await announcements.said(in: app) == ["Problem: 3 folders couldn't be read"])
        try show([folders[1]])
        #expect(await announcements.said(in: app) == [], "two are solved")
    }
}
#endif
