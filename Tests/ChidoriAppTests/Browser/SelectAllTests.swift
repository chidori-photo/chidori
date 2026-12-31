// Scenarios: features/browsing/selection.feature
#if DEBUG
import AppKit
import SwiftUI
import Testing
import ChidoriDomain
@testable import ChidoriApp

/// What has the keyboard in the library's window.
enum KeyboardPlace: CaseIterable {
    case folderTree, rightPanel, grid, filmstrip, nothing
}

@MainActor
private extension HostedApp {
    /// The whole app in front, with the panel on the right and 200 photos.
    static func inFront(photos: Int = 200) async throws -> HostedApp {
        let app = await HostedApp(PreviewFixtures.makeModel(), size: NSSize(width: 1_440, height: 850))
        app.model.showsRightPanel = true
        await app.settle()
        try await app.selectTwoFolders()
        try await app.showPhotos(photos)
        app.window.isInFront = true
        return app
    }

    /// As with a click on one folder and a Command click on another.
    func selectTwoFolders() async throws {
        let tree = try folderTree()
        try #require(window.makeFirstResponder(tree))
        let open = try #require(tree.selectedRowIndexes.first)
        let other = try #require((0..<tree.numberOfRows).first { $0 != open })
        tree.selectRowIndexes([other], byExtendingSelection: true)
        await settle()
        try #require(model.selectedFolderIDs.count == 2 && model.openContents != nil)
    }

    func giveKeyboard(to place: KeyboardPlace) throws {
        let view: NSView?
        switch place {
        case .folderTree: view = try folderTree()
        case .rightPanel: view = try panelLists()[0]
        case .grid: view = try grid()
        case .filmstrip:
            let filmstripView: NSCollectionView = try #require(filmstrip)
            view = filmstripView
        case .nothing: view = nil
        }
        try #require(window.makeFirstResponder(view))
    }
}

/// A window beside the library's, such as the settings or a sheet.
@MainActor
private func makeOtherWindow() -> PretendWindow {
    let window = PretendWindow(
        contentRect: NSRect(x: 0, y: 0, width: 300, height: 400), styleMask: .titled, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    return window
}

extension WindowTests {
    @Test(arguments: KeyboardPlace.allCases, MenuUse.allCases)
    func selectAllMeansThePhotosFromAnywhere(place: KeyboardPlace, use: MenuUse) async throws {
        let app = try await HostedApp.inFront()
        defer { app.close() }
        let spoken = RecordedAnnouncements()
        defer { spoken.stop() }
        // The active photo is out of view.
        app.model.selectItem(10_003)
        await app.settle()
        try app.scrollGrid(to: 1_000)
        try app.giveKeyboard(to: place)
        _ = await spoken.said(in: app)
        let keyboard = app.window.firstResponder
        let folders = app.model.selectedFolderIDs
        let rows = try app.folderTree().selectedRowIndexes
        let inView = try app.photosInView()
        try #require(inView.range.lowerBound > 2)

        #expect(try chooseSelectAll(with: use), "it is enabled")
        #expect(await spoken.said(in: app) == ["200 selected, photo-3.jpg is active"])
        #expect(app.model.selection.count == 200)
        #expect(app.model.selection.activeID == 10_003)
        #expect(app.window.firstResponder === keyboard)
        #expect(try app.photosInView() == inView)
        #expect(try app.folderTree().selectedRowIndexes == rows)
        #expect(app.model.selectedFolderIDs == folders)
        #expect(app.model.selectionLabelMenu.title == "Color Label for 2 Folders")

        try app.pressAnywhere("d", .command)
        await app.settle()
        #expect(app.model.selection.isEmpty)
        #expect(app.window.firstResponder === keyboard)
        #expect(try app.photosInView() == inView)
        #expect(app.model.selectedFolderIDs == folders)
    }

    @Test func selectAllFromTheTreeStartsWithThePhotoThatISee() async throws {
        let app = try await HostedApp.inFront()
        defer { app.close() }
        try app.scrollGrid(to: 1_000)
        await app.settle()
        try app.giveKeyboard(to: .folderTree)
        let inView = try app.photosInView()
        #expect(try chooseSelectAll(with: .key))
        await app.settle()
        #expect(app.model.selection.count == 200)
        #expect(app.model.selection.activeID == Int64(10_001 + inView.range.lowerBound))
        #expect(try app.photosInView() == inView)
    }

    @Test(arguments: [false, true], MenuUse.allCases)
    func selectAllWorksInLoupeView(isTree: Bool, use: MenuUse) async throws {
        let app = try await HostedApp.inFront()
        defer { app.close() }
        app.model.selectItem(10_003)
        app.model.openLoupe()
        await app.settle()
        let photo = try #require(app.largePhoto)
        try #require(app.window.makeFirstResponder(isTree ? app.folderTree() : photo))
        let keyboard = app.window.firstResponder
        #expect(try chooseSelectAll(with: use))
        await app.settle()
        #expect(app.model.selection.count == 200 && app.model.selection.activeID == 10_003)
        #expect(app.window.firstResponder === keyboard)
        #expect(app.largePhoto === photo)
        try app.pressAnywhere("d", .command)
        #expect(app.model.selection.isEmpty)
        #expect(app.model.selectedFolderIDs.count == 2)
    }

    /// The fields for adding keywords and above the Keyword List, and a keyword's name.
    @Test(arguments: ["Add Keywords", "Keyword List", "rename"], MenuUse.allCases)
    func selectAllMeansTheTextThatITypeIn(field: String, use: MenuUse) async throws {
        let app = try await HostedApp.inFront()
        defer { app.close() }
        app.model.selectItem(10_003)
        await waitUntil { app.model.keywordList.tree != nil }
        if field == "rename" {
            app.model.startRenamingKeyword(try app.model.keywordID("Family"))
        } else {
            let name = field == "Keyword List" ? KeywordText.listFieldName : field
            try #require(app.window.makeFirstResponder(app.keywordFieldNamed(name)))
        }
        await waitUntil { app.window.firstResponder is NSTextView }
        let editor = try #require(app.window.firstResponder as? NSTextView)
        editor.string = "Rome"
        editor.setSelectedRange(NSRange(location: 4, length: 0))
        #expect(try chooseSelectAll(with: use))
        #expect(editor.selectedRange() == NSRange(location: 0, length: 4))
        #expect(app.model.selection == MediaSelection(10_003))
        #expect(app.window.firstResponder === editor)
    }

    /// The popover for filtering by keywords and the settings are windows of their own.
    @Test(arguments: [false, true])
    func selectAllMeansTheTextInAnotherWindow(isFilter: Bool) async throws {
        let app = try await HostedApp.inFront()
        defer { app.close() }
        try app.giveKeyboard(to: .grid)
        app.window.isInFront = false
        let other = makeOtherWindow()
        defer { other.close() }
        if isFilter {
            other.contentView = NSHostingView(rootView: FilterKeywordList(model: app.model))
        } else {
            let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 200, height: 24))
            other.contentView?.addSubview(field)
            other.makeFirstResponder(field)
        }
        other.isInFront = true
        await waitUntil {
            other.layoutIfNeeded()
            return other.firstResponder is NSTextView
        }
        let editor = try #require(other.firstResponder as? NSTextView)
        editor.string = "Rome"
        editor.setSelectedRange(NSRange(location: 4, length: 0))
        #expect(try chooseSelectAll(with: .key))
        #expect(editor.selectedRange() == NSRange(location: 0, length: 4))
        #expect(app.model.selection.isEmpty)
    }

    /// A sheet or a question waits for an answer, and nothing in it can be selected.
    @Test(arguments: KeyboardPlace.allCases)
    func aSheetKeepsTheKeysFromThePhotosBehindIt(place: KeyboardPlace) async throws {
        let app = try await HostedApp.inFront()
        defer { app.close() }
        app.model.selectItem(10_003)
        await app.settle()
        try app.giveKeyboard(to: place)
        app.window.isInFront = false
        app.window.isBehindSheet = true
        let sheet = makeOtherWindow()
        defer { sheet.close() }
        sheet.isInFront = true
        let rows = try app.folderTree().selectedRowIndexes
        for use in MenuUse.allCases {
            #expect(try !chooseSelectAll(with: use))
        }
        try app.pressAnywhere("d", .command, in: sheet)
        #expect(app.model.selection == MediaSelection(10_003))
        #expect(try app.folderTree().selectedRowIndexes == rows)
    }

    /// In the tree, it would otherwise select all folders.
    @Test(arguments: [false, true])
    func selectAllIsDisabledWithoutPhotos(hasFolder: Bool) async throws {
        let app = try await HostedApp.inFront()
        defer { app.close() }
        let folder = try #require(app.model.folderContents?.folder)
        app.model.folderContents = hasFolder ? OpenFolderContents(
            folder: folder, snapshot: try MediaIDSnapshot(folderID: folder.id, itemIDs: []),
            loadedItems: LoadedMediaItems([])) : nil
        await app.settle()
        try app.giveKeyboard(to: .folderTree)
        let rows = try app.folderTree().selectedRowIndexes
        for use in MenuUse.allCases {
            #expect(try !chooseSelectAll(with: use))
        }
        #expect(try app.folderTree().selectedRowIndexes == rows)
        #expect(app.model.selection.isEmpty)
    }
}
#endif
