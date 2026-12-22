// Scenarios: features/browsing/smallest-window.feature
#if DEBUG
import AppKit
import SwiftUI
import Testing
import ChidoriDomain
@testable import ChidoriApp

/// The whole app in a window that is never shown. The tests measure what SwiftUI
/// and AppKit really lay out in it.
@MainActor
private final class HostedApp {
    /// The smallest size the app's window can get.
    static let smallest = NSSize(width: 720, height: 500)

    let model: AppModel
    private let window: NSWindow

    init(_ model: AppModel, size: NSSize = HostedApp.smallest) async {
        self.model = model
        window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .resizable],
            backing: .buffered,
            defer: false
        )
        // Otherwise closing it would release it a second time.
        window.isReleasedWhenClosed = false
        // SwiftUI describes its controls to assistive apps only while one is
        // running. This makes it do so here too.
        window.contentView = NSHostingView(
            rootView: AppShellView(model: model).environment(\.accessibilityEnabled, true)
        )
        await resize(to: size)
    }

    func close() {
        window.close()
    }

    func resize(to size: NSSize) async {
        window.setContentSize(size)
        await settle()
    }

    /// Lets SwiftUI apply changes of the model and lay out the window.
    func settle() async {
        for _ in 0..<3 {
            window.layoutIfNeeded()
            try? await Task.sleep(for: .milliseconds(30))
        }
        window.layoutIfNeeded()
    }

    func select(_ name: String?) async throws {
        let items = try #require(model.folderContents).items
        model.selectedItemID = try name.map { name in
            try #require(items.first { $0.displayName == name }).id
        }
        await settle()
    }

    private func views<V: NSView>(_ type: V.Type, in view: NSView? = nil) -> [V] {
        guard let view = view ?? window.contentView else {
            return []
        }
        return (view as? V).map { [$0] } ?? view.subviews.flatMap { views(type, in: $0) }
    }

    func splitView() throws -> NSSplitView {
        try #require(views(NSSplitView.self).first)
    }

    func folderPaneWidth() throws -> CGFloat {
        try #require(try splitView().arrangedSubviews.first).frame.width
    }

    var filmstrip: NSCollectionView? {
        views(NSCollectionView.self).first { $0.accessibilityLabel() == "Filmstrip" }
    }

    /// The part of the window that shows the photos.
    func gridFrame() throws -> NSRect {
        let grid = try #require(views(NSCollectionView.self).first {
            $0.accessibilityLabel()?.hasPrefix("Items in") == true
        })
        let scrollView = try #require(grid.enclosingScrollView)
        return scrollView.convert(scrollView.bounds, to: nil)
    }

    /// Whether an item's whole cell, with its name, is inside the visible part.
    func showsWholeCell(ofItem index: Int, in view: NSCollectionView) throws -> Bool {
        let cell = try #require(view.layoutAttributesForItem(at: IndexPath(item: index, section: 0)))
        return view.visibleRect.contains(cell.frame)
    }

    func showsFullRow() throws -> Bool {
        let grid = try #require(views(NSCollectionView.self).first)
        return try showsWholeCell(ofItem: 0, in: grid)
    }

    func gridScrollOffset() throws -> CGFloat {
        try #require(views(NSCollectionView.self).first).visibleRect.minY
    }

    /// The controls above the photos as VoiceOver finds them: label and frame.
    func controls(_ roles: Set<String>) throws -> [String: NSRect] {
        let content = try #require(try splitView().arrangedSubviews.last)
        var found: [String: NSRect] = [:]
        // SwiftUI's accessibility elements only answer Objective-C messages, so
        // they are asked by name.
        func collect(_ element: NSObject) {
            let role = element.value(forKey: "accessibilityRole") as? String ?? ""
            guard !["AXList", "AXScrollArea"].contains(role) else {
                return
            }
            if roles.contains(role), let frame = element.value(forKey: "accessibilityFrame") as? NSRect {
                // A menu's label is its title.
                let label = element.value(forKey: "accessibilityLabel") as? String
                    ?? (element.value(forKey: "accessibilityTitle") as? NSAttributedString)?.string
                    ?? element.value(forKey: "accessibilityTitle") as? String
                found[label ?? ""] = frame
            }
            let children = element.value(forKey: "accessibilityChildren") as? [NSObject] ?? []
            children.forEach(collect)
        }
        collect(content)
        return found
    }

    func buttons() throws -> [String: NSRect] {
        try controls(["AXButton", "AXMenuButton", "AXPopUpButton"])
    }

    /// The space the controls can use.
    func contentWidth() throws -> CGFloat {
        try #require(try splitView().arrangedSubviews.last).frame.width
    }
}

@MainActor
@Test func theTestsUseTheSmallestWindow() {
    let app = NSHostingController(rootView: AppShellView(model: PreviewFixtures.makeModel()))
    #expect(app.sizeThatFits(in: .zero) == HostedApp.smallest)
}

@MainActor
@Test func smallestWindowShowsAFullRowOfPhotos() async throws {
    let contents = try #require(PreviewFixtures.makeModel().folderContents)
    func show(_ state: IndexState, _ failure: FolderFailure?) -> AppModel {
        let model = PreviewFixtures.makeFailedFoldersModel()
        let folder = contents.folder
        model.folderContents = OpenFolderContents(
            folder: Folder(
                id: folder.id,
                volumeID: folder.volumeID,
                parentID: folder.parentID,
                path: folder.path,
                indexState: state,
                colorLabel: folder.colorLabel,
                failure: failure
            ),
            snapshot: contents.snapshot,
            loadedItems: contents.loadedItems
        )
        return model
    }
    let cases: [(String, AppModel)] = [
        ("no problem", PreviewFixtures.makeModel()),
        ("a problem line", PreviewFixtures.makeFailedFoldersModel()),
        ("indexing", PreviewFixtures.makeIndexingModel()),
        ("a problem line and a stale folder", show(.stale, nil)),
        ("a folder that took too long", show(.stale, .timedOut)),
        ("a folder that can't be opened", show(.stale, .permissionDenied)),
        ("a damaged folder", show(.stale, .unreadable)),
    ]
    for (name, model) in cases {
        let app = await HostedApp(model)
        defer { app.close() }
        let height = try app.gridFrame().height
        #expect(try app.showsFullRow(), "\(name): the photos have \(height) points")
        #expect(try app.gridScrollOffset() == 0, "\(name): the folder opens at its top")
    }
}

@MainActor
@Test func filmstripMakesRoomForThePhotosInAShortWindow() async throws {
    let app = await HostedApp(PreviewFixtures.makeModel(), size: NSSize(width: 720, height: 900))
    defer { app.close() }
    #expect(app.filmstrip != nil)

    // The last photo is out of view when the filmstrip starts at its beginning.
    try await app.select("sunset.jpg")
    await app.resize(to: HostedApp.smallest)
    #expect(app.filmstrip == nil)

    await app.resize(to: NSSize(width: 720, height: 900))
    let filmstrip = try #require(app.filmstrip)
    let last = try #require(app.model.folderContents).snapshot.count - 1
    #expect(filmstrip.selectionIndexPaths == [IndexPath(item: last, section: 0)])
    #expect(try app.showsWholeCell(ofItem: last, in: filmstrip))
}

@MainActor
@Test func noButtonTitleIsCutOffInTheNarrowestWindow() async throws {
    let model = PreviewFixtures.makeModel()
    // The widest titles: a purple label, Capture Date and the root folder's
    // Reindex Folder…, which has three dots because it asks first.
    model.folderSortOrder = .captureDate
    let contents = try #require(model.folderContents)
    let root = try #require(model.folderRows.first).folder
    model.selectedFolderID = root.id
    model.folderContents = OpenFolderContents(
        folder: Folder(
            id: root.id,
            volumeID: root.volumeID,
            parentID: nil,
            path: root.path,
            indexState: .indexed,
            colorLabel: .purple
        ),
        snapshot: contents.snapshot,
        loadedItems: contents.loadedItems
    )
    let app = await HostedApp(model)
    defer { app.close() }
    // The video has a purple label and one more action than a photo.
    try await app.select("clip.mkv")
    let narrow = try app.buttons()
    // Also with the widest folder pane that fits.
    try app.splitView().setPosition(340, ofDividerAt: 0)
    await app.settle()
    let narrowest = try app.buttons()
    let narrowestWidth = try app.contentWidth()

    // Wide enough for every title. The controls are arranged differently in the
    // widest window, so both are needed to find each of them.
    var wide: [String: NSRect] = [:]
    for width in [900.0, 1_440] {
        await app.resize(to: NSSize(width: width, height: 500))
        try app.splitView().setPosition(210, ofDividerAt: 0)
        await app.settle()
        wide.merge(try app.buttons()) { max($0.width, $1.width) == $0.width ? $0 : $1 }
    }

    #expect(narrow.count >= 4)
    #expect(narrowest.count == narrow.count)
    for (label, frame) in narrow {
        let full = try #require(wide[label], "\(label) is missing in a wide window")
        let smallest = try #require(narrowest[label])
        #expect(frame.width >= full.width, "\(label)")
        #expect(smallest.width >= full.width, "\(label) next to the widest pane")
        #expect(smallest.maxX <= HostedApp.smallest.width, "\(label) ends in the window")
        #expect(smallest.minX >= HostedApp.smallest.width - narrowestWidth, "\(label) starts beside the pane")
    }
}

@MainActor
@Test func nothingMovesWhenAPhotoIsSelected() async throws {
    for size in [HostedApp.smallest, NSSize(width: 1_440, height: 900)] {
        let app = await HostedApp(PreviewFixtures.makeModel(), size: size)
        defer { app.close() }
        try await app.select(nil)
        let grid = try app.gridFrame()
        let slider = try #require(try app.controls(["AXSlider"])["Thumbnail size"])
        for name in ["beach.jpg", "clip.mkv", "missing.jpg", "notes.xyz", nil] {
            try await app.select(name)
            #expect(try app.gridFrame() == grid, "\(name ?? "nothing") selected")
            #expect(try app.controls(["AXSlider"])["Thumbnail size"] == slider)
        }
    }
}

/// In these windows the controls would just fit on fewer lines with a short label.
@MainActor
@Test func aLongerColorLabelDoesNotRearrangeTheControls() async throws {
    let model = PreviewFixtures.makeModel()
    let contents = try #require(model.folderContents)
    let app = await HostedApp(model, size: NSSize(width: 900, height: 900))
    defer { app.close() }
    func label(_ label: ChidoriDomain.Label?) async {
        let folder = contents.folder
        model.folderContents = OpenFolderContents(
            folder: Folder(
                id: folder.id,
                volumeID: folder.volumeID,
                parentID: folder.parentID,
                path: folder.path,
                indexState: folder.indexState,
                colorLabel: label
            ),
            snapshot: contents.snapshot,
            loadedItems: contents.loadedItems
        )
        await app.settle()
    }
    for width in stride(from: 880.0, through: 960, by: 10) {
        await app.resize(to: NSSize(width: width, height: 900))
        await label(.red)
        let grid = try app.gridFrame()
        await label(.purple)
        #expect(try app.gridFrame() == grid, "folder label in a window of \(width)")
    }
    for width in stride(from: 1_080.0, through: 1_160, by: 10) {
        await app.resize(to: NSSize(width: width, height: 900))
        // Red and purple.
        try await app.select("beach.jpg")
        let slider = try #require(try app.controls(["AXSlider"])["Thumbnail size"])
        try await app.select("clip.mkv")
        #expect(
            try app.controls(["AXSlider"])["Thumbnail size"] == slider,
            "photo label in a window of \(width)"
        )
    }
}

@MainActor
@Test func selectedItemThatCannotBeReadIsNotCalledLoading() {
    func text(_ name: String?, selected: Int64?) -> String {
        FolderContentsView.itemNameText(name, selectedID: selected, unavailableIDs: [2])
    }
    #expect(text(nil, selected: nil) == "Nothing selected")
    #expect(text("beach.jpg", selected: 1) == "beach.jpg")
    #expect(text(nil, selected: 1) == "Loading…")
    #expect(text(nil, selected: 2) == "Unavailable")
}

@MainActor
@Test func folderPaneOpensAtItsIdealWidthAndKeepsMine() async throws {
    for width in [720.0, 1_440] {
        let app = await HostedApp(PreviewFixtures.makeModel(), size: NSSize(width: width, height: 600))
        defer { app.close() }
        #expect(try app.folderPaneWidth() == 260)

        // What dragging its edge does.
        try app.splitView().setPosition(230, ofDividerAt: 0)
        await app.settle()
        #expect(try app.folderPaneWidth() == 230)
        await app.resize(to: NSSize(width: 1_000, height: 600))
        #expect(try app.folderPaneWidth() == 230)
        // Opening a folder or a status change updates the views around it.
        app.model.isRescanning = true
        await app.settle()
        #expect(try app.folderPaneWidth() == 230)

        try app.splitView().setPosition(320, ofDividerAt: 0)
        await app.settle()
        #expect(try app.folderPaneWidth() == 320)
    }
}
#endif
