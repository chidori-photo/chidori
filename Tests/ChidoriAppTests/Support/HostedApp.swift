#if DEBUG
import AppKit
import Observation
import SwiftUI
import Testing
import ChidoriDomain
import TestSupport
@testable import ChidoriApp

/// The tests that lay out whole windows. That keeps the main thread busy, so they
/// run one after another (`.serialized`). Otherwise tests that run at the same time
/// could wait for it longer than they allow.
@MainActor
@Suite(.serialized)
struct WindowTests {}

/// The seeds for a test that does random things in a whole window, which takes seconds for
/// each. A merge tries the first ones, so that everybody doesn't wait for the rest. The nightly
/// run tries another third of them each day, so all of them in three days.
///
/// Only for tests about where something is in the window. Random tests about labels, keywords
/// and ratings always run in full (docs/CI.md).
func layoutSeeds(_ all: ClosedRange<UInt64>, inMerge count: Int) -> ArraySlice<UInt64> {
    let (environment, seeds) = (ProcessInfo.processInfo.environment, Array(all))
    if environment["CHIDORI_ALL_LAYOUT_SEEDS"] == "1" { return seeds[...] }
    guard let day = environment["CHIDORI_LAYOUT_SEEDS_DAY"].flatMap(UInt.init) else {
        return seeds.prefix(count)
    }
    let part = Int(day % 3)
    return seeds[seeds.count * part / 3..<seeds.count * (part + 1) / 3]
}

/// SwiftUI describes what is in a `ScrollView` only once an assistive app has set this
/// attribute, as VoiceOver does. It counts for this test process alone.
@MainActor
func describeScrolledContent() {
    NSApplication.shared.accessibilitySetValue(
        true, forAttribute: NSAccessibility.Attribute(rawValue: "AXEnhancedUserInterface")
    )
}

/// Returns the next time the main thread is about to sleep, because it has done all the
/// work that was waiting for it: updates of SwiftUI and AppKit, and tasks of the main actor.
///
/// The run loop is what hands the main thread its work, and an observer is how it tells
/// that there is none left. Resuming the test is new work, so it wakes up again at once.
@MainActor
func waitUntilMainThreadIsIdle() async {
    await withCheckedContinuation { continuation in
        // The highest order comes last, after the observers that lay out and draw.
        let observer = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue, false, .max) { _, _ in
            continuation.resume()
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
    }
    forbidVisibleWindows()
}

extension NSHostingView {
    /// What SwiftUI's own windows call when they close and open. Setting it takes no view anywhere. It
    /// runs `onDisappear` or `onAppear` of `AppShellView`, but not of the sidebar, the filmstrip or Loupe
    /// view, which are in columns with a hosting view of their own. Their tasks go on.
    ///
    /// SwiftUI exports it, but the SDK's Swift interface leaves it out. `@_silgen_name` names the
    /// function of the library that a declaration without a body stands for.
    @_silgen_name("$s7SwiftUI13NSHostingViewC16isHiddenForReuseSbvsTj")
    fileprivate func setHiddenForReuse(_ isHidden: Bool)
}

/// The whole app in a window that is never shown. The tests measure what SwiftUI
/// and AppKit really lay out in it.
@MainActor
final class HostedApp {
    /// The smallest size the app's window can get, without its toolbar. The photos have the
    /// least room in it while the right panel is shown.
    nonisolated static let smallest = NSSize(width: 960, height: 500)

    /// A window whose rows of photos are as wide as in a window of this size without a
    /// permanent scroll bar. GitHub's Mac always shows scroll bars, and in the same window
    /// fewer columns can fit there. For tests that count columns or points.
    static func size(width: Double, height: Double) -> NSSize {
        NSSize(width: width + spaceForScrollBar(), height: height)
    }

    /// What a permanent scroll bar takes. The filmstrip is so much higher with one, and leaves
    /// so much less to the photos above it.
    ///
    /// - Parameter scrollBars: Nil for those that this Mac shows.
    static func spaceForScrollBar(_ scrollBars: NSScroller.Style? = nil) -> Double {
        (scrollBars ?? NSScroller.preferredScrollerStyle) == .legacy
            ? NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy) : 0
    }

    let model: AppModel
    let window: PretendWindow
    /// Which scroll bars macOS shows while the window is open.
    private let scrollBars: NSScroller.Style?
    /// Shows the app again, with Reduce Motion on or off.
    private let show: (_ reducesMotion: Bool) -> Void
    /// Tells SwiftUI that the window has closed, or that it is open.
    private let setClosed: (Bool) -> Void
    /// Whether it was open on the screen when it was closed.
    private var wasOpen = false

    /// - Parameters:
    ///   - size: The size of the window below its toolbar.
    ///   - scrollBars: Which ones macOS shows until the window is closed. Nil for those that
    ///     this Mac shows.
    ///   - pixelsPerPoint: Nil for those of this Mac's display.
    init(
        _ model: AppModel, size: NSSize = HostedApp.smallest, scrollBars: NSScroller.Style? = nil,
        pixelsPerPoint: CGFloat? = nil
    ) async {
        self.model = model
        self.scrollBars = scrollBars
        // The app would take one that is left of the test before for the key or click that it handles now.
        NSApplication.shared.setValue(nil, forKey: "currentEvent")
        PreferredScrollBars.style = scrollBars
        // Messages are at their place at once, unless a test looks at how they get there.
        Motion.timeScale = (0, 0)
        window = PretendWindow(
            contentRect: NSRect(origin: .zero, size: size),
            // SwiftUI's own windows also reach under their toolbar.
            styleMask: [.titled, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.pixelsPerPoint = pixelsPerPoint
        // Otherwise closing it would release it a second time.
        window.isReleasedWhenClosed = false
        // SwiftUI describes its controls to assistive apps only while one is
        // running. This makes it do so here too.
        describeScrolledContent()
        // `accessibilityReduceMotion` can't be set. SwiftUI has this one for tests and
        // previews, and it changes the other.
        func content(reducesMotion: Bool) -> some View {
            AppShellView(model: model)
                .environment(\.accessibilityEnabled, true)
                .environment(\._accessibilityReduceMotion, reducesMotion)
        }
        let host = NSHostingView(rootView: content(reducesMotion: false))
        show = { host.rootView = content(reducesMotion: $0) }
        setClosed = { host.setHiddenForReuse($0) }
        // Passes the title and the toolbar on to the window, which otherwise only
        // SwiftUI's own windows show.
        host.sceneBridgingOptions = .all
        window.contentView = host
        await settle()
        await resize(to: size)
    }

    /// Closes it as the user does, with the red button or ⌘W. All views stay in the window, but
    /// `onDisappear` of `AppShellView` runs and the toolbar goes. `reopen` shows the same views again.
    ///
    /// SwiftUI's own window does that. A trial app on macOS 27.4 had the same views in the same window
    /// 21 minutes after closing (#1096), and SwiftUI's code for closing a window (`windowWillClose`)
    /// makes the call that this makes.
    func close() {
        wasOpen = window.isVisible
        setClosed(true)
        window.close()
        PreferredScrollBars.style = nil
    }

    /// Opens it again after `close`, as a click on chidori in the Dock does.
    func reopen() async {
        PreferredScrollBars.style = scrollBars
        setClosed(false)
        if wasOpen { window.openUnseen() }
        await settle()
    }

    /// Closes it and takes the views out of it. Nothing that the user does comes to that. It is
    /// for the end of a test, and for one that shows the same model in new views, with a new
    /// `HostedApp`.
    func closeForGood() {
        close()
        window.contentView = nil
    }

    /// What turning Reduce Motion on or off in System Settings does to the window.
    func setReduceMotion(_ isOn: Bool) async {
        show(isOn)
        await settle()
    }

    func resize(to size: NSSize) async {
        let toolbar = window.frame.height - window.contentLayoutRect.height
        window.setContentSize(NSSize(width: size.width, height: size.height + toolbar))
        await settle()
    }

    /// The least room that the photos and their toolbar can get: in the smallest window,
    /// between a sidebar of 300 points and the right panel, which has 240 and a line. With other
    /// widths of both, the photos keep as much (`SideWidths.smallestPhotos`).
    nonisolated static let narrowestPhotos: CGFloat = 419

    /// Shows the right panel beside a sidebar of 300 points, and gives the window the width that
    /// leaves the photos this much room. Fails if they get another width, or if the window
    /// can't be that small.
    func resizePhotos(
        to width: CGFloat, height: CGFloat = 600, sourceLocation: SourceLocation = #_sourceLocation
    ) async throws {
        model.showsRightPanel = true
        try splitView().setPosition(300, ofDividerAt: 0)
        await settle()
        let size = NSSize(width: width - Self.narrowestPhotos + Self.smallest.width, height: height)
        try #require(size.width >= Self.smallest.width, sourceLocation: sourceLocation)
        await resize(to: size)
        // The grid gets wider with a toolbar that doesn't fit, so its frame alone isn't enough.
        let column = try photoColumn()
        try #require(column.end - column.start == width, sourceLocation: sourceLocation)
        try #require(try gridFrame().width == width, sourceLocation: sourceLocation)
    }

    /// The grid, if it is shown, and the filmstrip.
    var lists: [ThumbnailCollectionView] { views(ThumbnailCollectionView.self) }

    /// Fails for each list that doesn't draw every photo that should be in view, at its place. Where a
    /// list is scrolled to, and what its layout says, can both be right while it is empty (#1096).
    /// macOS then does so only in an open window (`PretendWindow.openFarAway`).
    @discardableResult
    func expectCellsInView(
        _ comment: Comment? = nil, sourceLocation: SourceLocation = #_sourceLocation
    ) throws -> [ThumbnailCollectionItem] {
        let photos = try #require(model.openContents, sourceLocation: sourceLocation).snapshot.itemIDs
        return try lists.flatMap { list in
            let clip = try #require(list.enclosingScrollView, sourceLocation: sourceLocation).contentView
            let places = list.collectionViewLayout?.layoutAttributesForElements(in: clip.bounds) ?? []
            try #require(!places.isEmpty, sourceLocation: sourceLocation)
            let cells = places.compactMap { place -> ThumbnailCollectionItem? in
                guard let path = place.indexPath, let cell = list.item(at: path) as? ThumbnailCollectionItem,
                      cell.representedItemID == photos[path.item], cell.view.frame == place.frame,
                      !cell.view.isHiddenOrHasHiddenAncestor else { return nil }
                return cell
            }
            let name = list.coordinator?.layout == .grid ? "grid" : "filmstrip"
            // Required, because without cells there is no picture to wait for.
            try #require(
                cells.count == places.count, "\(name) \(comment.map { "\($0)" } ?? "")", sourceLocation: sourceLocation)
            return cells
        }
    }

    /// Fails if a list only has its photos because `CellsInView` noticed that they weren't there.
    func expectNoRepair(sourceLocation: SourceLocation = #_sourceLocation) async {
        for list in lists {
            await waitUntil { !list.cellsInView.isLooking }
            #expect(list.cellsInView.repairCount == 0, sourceLocation: sourceLocation)
        }
    }

    /// Lets SwiftUI apply changes of the model and lay out the window. Returns once the
    /// main thread has nothing left to do and that no longer moves any view.
    ///
    /// While the window is minimized, it leaves the layout to macOS, which lays out nothing then
    /// before the window is back.
    ///
    /// It doesn't wait for other threads, such as one that reads a photo, or for the
    /// sidebar to stop sliding: use `waitUntil` for those.
    ///
    /// Don't use it while something moves that `Motion.timeScale` slowed down. That still moves
    /// by a tiny part of a point in each turn, so this can go on for a minute.
    func settle() async {
        let deadline = SuspendingClock.now + hangLimit
        var before: [ViewState] = []
        var quietTurns = 0
        while quietTurns < 2 {
            guard SuspendingClock.now < deadline, !Task.isCancelled else {
                Issue.record("The window doesn't come to rest")
                return
            }
            if !window.isMiniaturized { window.layoutIfNeeded() }
            await waitUntilMainThreadIsIdle()
            if !window.isMiniaturized { window.layoutIfNeeded() }
            let now = viewStates()
            quietTurns = now == before ? quietTurns + 1 : 0
            before = now
        }
    }

    /// What shows that a view was moved, resized, scrolled or replaced.
    private struct ViewState: Equatable {
        let view: ObjectIdentifier
        let frame: NSRect
        let bounds: NSRect
    }

    private func viewStates() -> [ViewState] {
        var states: [ViewState] = []
        func collect(_ view: NSView) {
            states.append(ViewState(view: ObjectIdentifier(view), frame: view.frame, bounds: view.bounds))
            view.subviews.forEach(collect)
        }
        // The title and the toolbar are beside the content.
        (window.contentView?.superview ?? window.contentView).map(collect)
        return states
    }

    func select(_ name: String?) async throws {
        let items = try #require(model.folderContents).items
        model.selectItem(try name.map { name in
            try #require(items.first { $0.displayName == name }).id
        })
        await settle()
    }

    /// Fills the open folder with this many photos.
    func showPhotos(_ count: Int, metadata: TechnicalMetadata? = nil) async throws {
        try await showPhotos(numbers: 1...count, metadata: metadata)
    }

    /// Fills the open folder with the photos that have these numbers. A photo has the same
    /// number and ID each time, so this can also be a refresh that found some or lost some.
    ///
    /// - Parameter id: New photos have higher IDs than all others in the catalog. A test needs
    ///   its own if that matters and they come before the others.
    /// - Parameter settles: False if something then comes that `Motion.timeScale` slowed down.
    func showPhotos(
        numbers: some Collection<Int>, metadata: TechnicalMetadata? = nil,
        id: (Int) -> Int64 = { Int64(10_000 + $0) }, settles: Bool = true
    ) async throws {
        let contents = try #require(model.folderContents)
        let photo = try #require(contents.items.first { $0.kind == .photo && !$0.isMissing })
        let photos = try numbers.map { number in
            try MediaItem(
                id: id(number),
                volumeID: photo.volumeID,
                folderID: photo.folderID,
                kind: .photo,
                path: try RelativePath("\(#require(contents.folder).path.displayPath)/photo-\(number).jpg"),
                metadata: metadata ?? photo.metadata,
                fileSize: 1,
                modifiedAt: 1,
                dateAdded: 1,
                contentFingerprint: nil
            )
        }
        model.folderContents = OpenFolderContents(
            folder: try #require(contents.folder),
            snapshot: try MediaIDSnapshot(folderID: try #require(contents.folder).id, itemIDs: photos.map(\.id)),
            loadedItems: LoadedMediaItems(photos)
        )
        model.selection = MediaSelection()
        model.folderSnapshotRevision += 1
        if settles { await settle() }
    }

    /// Goes to a button as Tab does with Keyboard Navigation on. That is a setting of the
    /// whole Mac, so this looks for the button itself.
    func focusButton(_ name: String) async throws {
        // SwiftUI has a view for each control that Tab goes to, but only once macOS has looked
        // for the next one.
        window.selectNextKeyView(nil)
        await settle()
        func all(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(all) }
        for view in all(try #require(window.contentView)) where "\(type(of: view))".contains("KeyViewProxy") {
            window.makeFirstResponder(view)
            await settle()
            if try focusedButtons().keys.contains(name) { return }
        }
        try #require(try focusedButtons().keys.contains(name))
    }

    // MARK: - Views

    func views<V: NSView>(_ type: V.Type, in view: NSView? = nil) -> [V] {
        guard let view = view ?? window.contentView else {
            return []
        }
        return (view as? V).map { [$0] } ?? view.subviews.flatMap { views(type, in: $0) }
    }

    /// The one with the sidebar and the photos. The one around it has the right panel.
    func splitView() throws -> NSSplitView {
        func find(in view: NSView) -> NSSplitView? {
            let controller = (view as? NSSplitView)?.delegate as? NSSplitViewController
            if controller?.splitViewItems.first?.behavior == .sidebar { return controller?.splitView }
            return view.subviews.lazy.compactMap(find).first
        }
        return try #require(window.contentView.flatMap(find))
    }

    func folderPaneWidth() throws -> CGFloat {
        try #require(try splitView().arrangedSubviews.first).frame.width
    }

    /// Where the photos' column starts and ends in the window: what the sidebar and the right
    /// panel leave. The line between them belongs to the panel. Not where the grid does, because it gets wider
    /// with its toolbar and then goes on under both.
    func photoColumn() throws -> (start: CGFloat, end: CGFloat) {
        let panel = model.showsRightPanel ? try #require(try panelList().enclosingScrollView).frame.width : 0
        return (try folderPaneWidth(), try #require(window.contentView).frame.width - panel)
    }

    func folderTree() throws -> NSOutlineView {
        // SwiftUI's list in the panel on the right is an outline view too.
        try #require(views(NSOutlineView.self).first { $0.accessibilityLabel() == "Folders" })
    }

    // macOS slides the sidebar only while a display is on. A test would wait forever on a
    // Mac whose display sleeps, so the tests take the steps themselves. The slide begins
    // and ends as usual, with the calls that tell the views about it.

    /// Takes one step of a running slide: the sidebar is this wide now. macOS then gives
    /// up its own slide, so take the other steps and call `finishSliding` without an
    /// `await` in between.
    func slideSidebar(to width: CGFloat) throws {
        let splitView = try splitView()
        let sidebar = try #require(splitView.arrangedSubviews.first)
        // macOS changes the same constraint in each step.
        let constraint = try #require((splitView.constraints + sidebar.constraints).first {
            $0.firstItem === sidebar && $0.firstAttribute == .width && $0.secondItem == nil
        })
        constraint.constant = width
        window.layoutIfNeeded()
    }

    /// Ends the slide of the sidebar where macOS would end it. It starts a moment after
    /// the toggle, and until then this does nothing.
    func finishSliding() throws {
        let splitView = try splitView()
        guard splitView.inLiveResize else { return }
        let controller = try #require(splitView.delegate as? NSSplitViewController)
        let sidebar = try #require(controller.splitViewItems.first { $0.behavior == .sidebar })
        let isHidden = sidebar.isCollapsed
        if isHidden {
            // Otherwise the window would get wider below, to make room for it.
            try slideSidebar(to: 0)
        }
        // Setting this directly ends a slide. It has its new value already, and setting
        // the same one again would do nothing.
        sidebar.isCollapsed = !isHidden
        sidebar.isCollapsed = isHidden
        window.layoutIfNeeded()
    }

    /// What the sidebar's button, View > Hide Sidebar and its shortcut do.
    ///
    /// - Parameter start: Where the photos start once it has stopped sliding.
    func toggleSidebar(photosStartAt start: CGFloat) async throws {
        let controller = try #require(try splitView().delegate as? NSSplitViewController)
        controller.toggleSidebar(nil)
        await waitUntil {
            try? self.finishSliding()
            return (try? self.gridFrame().minX) == start
        }
        await settle()
    }

    var filmstrip: NSCollectionView? {
        views(NSCollectionView.self).first { $0.accessibilityLabel() == "Filmstrip" }
    }

    func grid() throws -> NSCollectionView {
        try #require(views(NSCollectionView.self).first {
            $0.accessibilityLabel()?.hasPrefix("Items in") == true
        })
    }

    /// `grid()` without a failure if there is none.
    var photoGrid: ThumbnailCollectionView? {
        views(ThumbnailCollectionView.self).first { $0.coordinator?.layout == .grid }
    }

    /// The photos that look selected: those with an outline in the grid, or in Loupe view the large one and those
    /// with an outline in the filmstrip.
    var photosSeenSelected: Set<Int64> {
        if let largePhoto {
            guard let itemID = largePhoto.itemID else { return [] }
            guard let filmstrip else { return [itemID] }
            return Set(selectedCells(in: filmstrip).compactMap {
                (filmstrip.item(at: $0) as? ThumbnailCollectionItem)?.representedItemID
            }).union([itemID])
        }
        guard let grid = photoGrid else { return [] }
        return Set(selectedCells(in: grid).compactMap {
            (grid.item(at: $0) as? ThumbnailCollectionItem)?.representedItemID
        })
    }

    /// Waits until the grid draws the size that the model asks for.
    func waitForChosenSize() async {
        await waitUntil {
            self.window.layoutIfNeeded()
            let cell = (try? self.grid()).flatMap { Self.cell(0, of: $0) }
            return cell?.width == self.model.gridRow.side + 2 * ThumbnailGridMetrics.besideThumbnail
        }
    }

    /// The positions of the photos in view that look selected.
    func selectedCells(
        in view: NSCollectionView, _ states: Set<ThumbnailCollectionItem.SelectionState> = [.single, .selected, .active]
    ) -> [Int] {
        view.indexPathsForVisibleItems().filter { path in
            (view.item(at: path) as? ThumbnailCollectionItem).map { states.contains($0.selectionState) } == true
        }.map(\.item).sorted()
    }

    /// Clicks on a photo as the mouse does, or on the space beside the photos.
    func click(
        _ index: Int?, in view: NSCollectionView, _ modifiers: NSEvent.ModifierFlags = [], clickCount: Int = 1
    ) async throws {
        let point: NSPoint
        if let index {
            let cell = try cellFrame(ofItem: index, in: view)
            point = NSPoint(x: cell.midX, y: cell.midY)
        } else {
            // The cells touch, so this is the edge of the view: below a photo in the filmstrip, and in
            // the grid before the first one of a row in the middle.
            let area = view.convert(view.visibleRect, to: nil)
            let cells = try view.indexPathsForVisibleItems().map { try cellFrame(ofItem: $0.item, in: view) }
            let cell = try #require(cells.filter { area.contains($0.insetBy(dx: 0, dy: $0.height / 3)) }.min { $0.minX < $1.minX })
            point = view.collectionViewLayout is FilmstripLayout
                ? NSPoint(x: cell.midX, y: cell.minY - 2) : NSPoint(x: cell.minX - 5, y: cell.midY)
        }
        let event = try #require(NSEvent.mouseEvent(
            with: .leftMouseDown, location: point, modifierFlags: modifiers, timestamp: 0,
            windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: clickCount, pressure: 1))
        // A window that isn't in front would take the click only to come to the front,
        // so the view under the mouse gets it directly.
        let content = try #require(window.contentView)
        let hit = try #require(content.hitTest(content.superview?.convert(point, from: nil) ?? point))
        // Other views could wait for the mouse button to be released.
        try #require(hit.isDescendant(of: view), "the photo has to be in view")
        hit.mouseDown(with: event)
        await settle()
    }

    /// The view under the mouse at this place in the window.
    func viewUnderMouse(at point: NSPoint) throws -> NSView? {
        let content = try #require(window.contentView)
        return content.hitTest(content.superview?.convert(point, from: nil) ?? point)
    }

    /// Presses a key in the view that has the keyboard focus.
    func press(_ key: Key, _ modifiers: NSEvent.ModifierFlags = []) async throws {
        try #require(window.firstResponder).keyDown(with: try keyEvent(key, modifiers))
        await settle()
    }

    func keyEvent(_ key: Key, _ modifiers: NSEvent.ModifierFlags = []) throws -> NSEvent {
        try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: modifiers.union(key.flags), timestamp: 0,
            windowNumber: window.windowNumber, context: nil, characters: key.characters,
            charactersIgnoringModifiers: key.characters, isARepeat: false, keyCode: key.code))
    }

    enum Key {
        case left, right, down, up, pageUp, pageDown, escape, returnKey, space, delete

        var code: UInt16 {
            switch self {
            case .left: 123
            case .right: 124
            case .down: 125
            case .up: 126
            case .pageUp: 116
            case .pageDown: 121
            case .escape: 53
            case .returnKey: 36
            case .space: 49
            case .delete: 51
            }
        }

        var characters: String {
            let scalar = switch self {
            case .left: NSLeftArrowFunctionKey
            case .right: NSRightArrowFunctionKey
            case .down: NSDownArrowFunctionKey
            case .up: NSUpArrowFunctionKey
            case .pageUp: NSPageUpFunctionKey
            case .pageDown: NSPageDownFunctionKey
            case .escape: 0x1b
            case .returnKey: 0x0d
            case .space: 0x20
            case .delete: 0x7f
            }
            return UnicodeScalar(scalar).map { String(Character($0)) } ?? ""
        }

        /// macOS sets these for the arrow keys and the page keys.
        var flags: NSEvent.ModifierFlags {
            switch self {
            case .left, .right, .down, .up: [.numericPad, .function]
            case .pageUp, .pageDown: .function
            case .escape, .returnKey, .space, .delete: []
            }
        }
    }

    var windowToolbarHeight: CGFloat { window.frame.height - window.contentLayoutRect.maxY }

    /// The whole grid, including what scrolls under the window's toolbar and its own.
    func gridFrame() throws -> NSRect {
        let scrollView = try #require(try grid().enclosingScrollView)
        return scrollView.convert(scrollView.bounds, to: nil)
    }

    /// The part of the grid that neither a message, the filter row nor a toolbar covers, in
    /// the window. It comes from where those are and not from what the grid believes.
    func uncoveredGridFrame() throws -> NSRect {
        let frame = try gridFrame()
        let top = try min(frame.maxY, barsEnd())
        // The grid goes on beneath its toolbar, to the lower edge of that.
        let bottom = try #require(strongBars(over: grid()).map(\.maxY).max())
        return NSRect(x: frame.minX, y: bottom, width: frame.width, height: top - bottom)
    }

    /// The lower edge of the messages and the filter row, or of the window's toolbar without
    /// any.
    func barsEnd() throws -> CGFloat {
        var end = window.contentLayoutRect.maxY
        if let area = messageArea {
            // With the line below it.
            end = min(end, area.convert(area.bounds, to: nil).minY - 1)
        }
        if let row = try controls(["AXGroup"])["Filter"] {
            end = min(end, window.convertFromScreen(row).minY)
        }
        return end
    }

    /// Where a photo's whole cell is in the window, with its name.
    func cellFrame(ofItem index: Int, in view: NSCollectionView? = nil) throws -> NSRect {
        let view = try view ?? grid()
        let cell = try #require(
            Self.cell(index, of: view),
            "\(view.accessibilityLabel() ?? "A view") has \(view.numberOfItems(inSection: 0)) photos")
        return view.convert(cell, to: nil)
    }

    /// Where a cell is in its view, or nil if the view has fewer photos. AppKit would end the
    /// test process then.
    private static func cell(_ index: Int, of view: NSCollectionView) -> NSRect? {
        guard index < view.numberOfItems(inSection: 0) else { return nil }
        return view.layoutAttributesForItem(at: IndexPath(item: index, section: 0))?.frame
    }

    /// Fails unless this view has the keyboard. Then it names the view that has it and all that
    /// show photos: SwiftUI decides when one that it replaced leaves the window.
    func expectKeyboard(
        in view: NSView, _ comment: String = "", sourceLocation: SourceLocation = #_sourceLocation
    ) {
        func name(_ view: NSResponder?) -> String {
            guard let view = view as? NSView else { return view.map { "\(type(of: $0))" } ?? "nothing" }
            let photos = (view as? NSCollectionView).map { ", \($0.numberOfItems(inSection: 0)) photos" } ?? ""
            return "\(type(of: view)) \"\(view.accessibilityLabel() ?? "")\"\(photos)"
        }
        let photoViews = (views(ThumbnailCollectionView.self) + views(LoupePhotoView.self)).map(name)
        // Asked before, because a failure prints all that the views hold: thousands of lines.
        let hasKeyboard = window.firstResponder === view
        #expect(
            hasKeyboard,
            "\(comment) \(name(window.firstResponder)) has the keyboard. In the window: \(photoViews)",
            sourceLocation: sourceLocation)
    }

    func showsWholeCell(ofItem index: Int) throws -> Bool {
        try uncoveredGridFrame().contains(cellFrame(ofItem: index))
    }

    func showsFullRow() throws -> Bool {
        try showsWholeCell(ofItem: 0)
    }

    /// Scrolls as far as the user can.
    func scrollGrid(toEnd: Bool) async throws {
        let scrollView = try #require(try grid().enclosingScrollView)
        let clip = scrollView.contentView
        var bounds = clip.bounds
        bounds.origin.y = toEnd ? 1_000_000 : -1_000_000
        clip.scroll(to: clip.constrainBoundsRect(bounds).origin)
        scrollView.reflectScrolledClipView(clip)
        await settle()
    }

    /// Scrolls the grid by this much, or as far as the user can.
    func scrollGrid(by distance: CGFloat) async throws {
        let scrollView = try #require(try grid().enclosingScrollView)
        let clip = scrollView.contentView
        clip.scroll(to: clip.constrainBoundsRect(clip.bounds.offsetBy(dx: 0, dy: distance)).origin)
        scrollView.reflectScrolledClipView(clip)
        await settle()
    }

    /// Scrolls the grid as the user does, and lets it note the topmost photo.
    ///
    /// - Parameter y: How far down in the grid is what then begins right below the window's toolbar.
    func scrollGrid(to y: CGFloat) throws {
        let scrollView = try #require(try grid().enclosingScrollView)
        scrollView.contentView.scroll(to: NSPoint(x: 0, y: y - windowToolbarHeight))
        scrollView.reflectScrolledClipView(scrollView.contentView)
    }

    /// Whether at least half of a cell can be seen. The grid counts from the top and the window
    /// from the bottom, so a cell whose middle is exactly at the upper edge is in view, and one
    /// whose middle is at the lower edge isn't.
    static func isHalf(_ cell: NSRect, in uncovered: NSRect) -> Bool {
        cell.midX >= uncovered.minX && cell.midX < uncovered.maxX
            && cell.midY > uncovered.minY && cell.midY <= uncovered.maxY
    }

    /// The photos that are at least half in view, and how far below the window's
    /// toolbar or the messages the first one is.
    func photosInView() throws -> (range: ClosedRange<Int>, distance: CGFloat) {
        let uncovered = try uncoveredGridFrame()
        let photos = try grid().indexPathsForVisibleItems().map(\.item).sorted().filter { index in
            let cell = try cellFrame(ofItem: index)
            return Self.isHalf(cell, in: uncovered)
        }
        let first = try #require(photos.first)
        let last = try #require(photos.last)
        return (first...last, uncovered.maxY - (try cellFrame(ofItem: first).maxY))
    }

    /// The area with the messages, if there are any.
    var messageArea: NSScrollView? {
        views(NSScrollView.self).first {
            !($0.documentView is NSCollectionView) && !($0.documentView is NSOutlineView) && !($0 is LoupeScrollView)
                // The Keyword List has one around its own.
                && !($0 is SidewaysScrollView)
        }
    }

    // MARK: - Controls

    /// The controls beside the sidebar as VoiceOver finds them: name and frame on
    /// the screen.
    ///
    /// - Parameter group: The name of an element. Only it and what is in it count then.
    func controls(
        _ roles: Set<String>, in views: [NSView]? = nil, inside group: String? = nil,
        onlyFocused: Bool = false, named name: @MainActor (NSObject) -> String = HostedApp.name
    ) throws -> [String: NSRect] {
        var found: [String: NSRect] = [:]
        // SwiftUI's accessibility elements only answer Objective-C messages, so
        // they are asked by name.
        func collect(_ element: NSObject, isInside: Bool) {
            // The scroll bars of AppKit have parts that don't answer.
            guard element.responds(to: NSSelectorFromString("accessibilityRole")),
                  let role = element.value(forKey: "accessibilityRole") as? String,
                  !["AXList", "AXScrollBar", "AXOutline"].contains(role) else {
                return
            }
            let isInside = isInside || Self.name(of: element) == group
            if isInside, roles.contains(role),
               !onlyFocused || element.value(forKey: "accessibilityFocused") as? Bool == true,
               let frame = element.value(forKey: "accessibilityFrame") as? NSRect {
                found[name(element)] = frame
            }
            let children = element.value(forKey: "accessibilityChildren") as? [NSObject] ?? []
            children.forEach { collect($0, isInside: isInside) }
        }
        try (views ?? [#require(window.contentView)] + toolbarViews).forEach { collect($0, isInside: group == nil) }
        return found
    }

    /// The controls of the toolbar below the photos: name and frame in the window.
    func photoToolbar() throws -> [String: NSRect] {
        try controls(Self.buttonRoles.union(["AXSlider"]), inside: "Photo toolbar").mapValues(window.convertFromScreen)
    }

    /// The controls of the toolbar below the photos that Tab goes to with Keyboard Navigation
    /// on, in its order. That is a setting of the whole Mac, so this follows the loop of views itself.
    func keyboardStops() async throws -> [(name: String, view: NSView)] {
        window.makeFirstResponder(try grid())
        // SwiftUI puts its views into the loop only once macOS has looked for the next one.
        window.selectNextKeyView(nil)
        await settle()
        let controls = try controls(Self.buttonRoles.union(["AXCheckBox", "AXSlider"]), inside: "Photo toolbar")
        // From the first to the last one. The group's own frame is smaller.
        let area = controls.values.reduce(NSRect.null) { $0.union($1) }
        var stops: [(name: String, view: NSView)] = []
        var seen: Set<ObjectIdentifier> = []
        var next: NSView? = try grid()
        while let view = next, seen.insert(ObjectIdentifier(view)).inserted {
            next = view.nextKeyView
            // SwiftUI has one of these for each control that isn't AppKit's.
            guard "\(type(of: view))".contains("KeyViewProxy") || view is NSButton && view.acceptsFirstResponder else {
                continue
            }
            let frame = window.convertToScreen(view.convert(view.bounds, to: nil))
            let middle = NSPoint(x: frame.midX, y: frame.midY)
            guard area.contains(middle) else { continue }
            stops.append((controls.first { $0.value.contains(middle) }?.key ?? "?", view))
        }
        return stops
    }

    /// The tooltip that the mouse gets at this place in the window, or nil.
    ///
    /// SwiftUI gives a view no `toolTip`. macOS asks an object of the hosting view for it,
    /// and for assistive apps an `accessibilityHint` takes its place. The names of both
    /// functions aren't in the SDK.
    func tooltip(at point: NSPoint) throws -> String? {
        let content = try #require(window.contentView)
        let ask = NSSelectorFromString("dynamicToolTipStringAtPoint:trackingRect:")
        typealias Ask = @convention(c) (NSObject, Selector, NSPoint, UnsafeMutablePointer<NSRect>) -> Unmanaged<AnyObject>?
        func all(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(all) }
        for view in all(content) where "\(type(of: view))".contains("NSHostingView") {
            guard let manager = view.perform(NSSelectorFromString("_dynamicToolTipManager"))?.takeUnretainedValue() as? NSObject,
                  let function = manager.method(for: ask) else { continue }
            var area = NSRect.zero
            let text = unsafeBitCast(function, to: Ask.self)(manager, ask, view.convert(point, from: nil), &area)
            if let text = text?.takeUnretainedValue() as? String, !text.isEmpty { return text }
        }
        return nil
    }

    /// What VoiceOver reads from element to element in the window's content.
    func namesInVoiceOverOrder() throws -> [String] {
        ExposedElement(try #require(window.contentView)).all.map(\.text).filter { !$0.isEmpty }
    }

    /// The only element with this role and label in the window's content, or nil. A second
    /// one fails the test.
    func element(
        _ role: String, _ label: String, sourceLocation: SourceLocation = #_sourceLocation
    ) throws -> NSObject? {
        try element(role, sourceLocation) { $0 == label }
    }

    func element(
        _ role: String, hasPrefix prefix: String, sourceLocation: SourceLocation = #_sourceLocation
    ) throws -> NSObject? {
        try element(role, sourceLocation) { $0.hasPrefix(prefix) }
    }

    private func element(
        _ role: String, _ sourceLocation: SourceLocation, where matches: (String) -> Bool
    ) throws -> NSObject? {
        var found: [NSObject] = []
        func search(_ element: NSObject) {
            guard element.responds(to: NSSelectorFromString("accessibilityRole")) else { return }
            if element.value(forKey: "accessibilityRole") as? String == role, matches(Self.name(of: element)) {
                found.append(element)
            }
            (element.value(forKey: "accessibilityChildren") as? [NSObject] ?? []).forEach(search)
        }
        search(try #require(window.contentView))
        #expect(found.count <= 1, "\(found.map(Self.name)) with the role \(role)", sourceLocation: sourceLocation)
        return found.first
    }

    private var toolbarViews: [NSView] {
        window.toolbar?.items.filter(\.isVisible).compactMap(\.view) ?? []
    }

    /// The buttons that macOS fills with the accent color in the window's toolbar.
    func tintedToolbarButtons() throws -> [String] {
        let tinted = try #require(window.toolbar).items.filter { $0.style == .prominent }
        return try Array(controls(Self.buttonRoles, in: tinted.compactMap(\.view)).keys)
    }

    private static func name(of element: NSObject) -> String {
        func text(_ key: String) -> String? {
            let value = element.value(forKey: key)
            let text = (value as? NSAttributedString)?.string ?? value as? String
            return text?.isEmpty == false ? text : nil
        }
        return text("accessibilityLabel") ?? text("accessibilityTitle") ?? ""
    }

    /// The menus of the grid's toolbar, by what they are set to. A menu has that in
    /// its title until its first update, and then in its value.
    func menus() throws -> [String: NSRect] {
        var found: [String: NSRect] = [:]
        for (name, frame) in try controls(["AXMenuButton", "AXPopUpButton"], named: { element in
            element.value(forKey: "accessibilityValue") as? String ?? Self.name(of: element)
        }) {
            found[name.replacing("Sort: ", with: "")] = frame
        }
        return found
    }

    static let buttonRoles: Set<String> = ["AXButton", "AXMenuButton", "AXPopUpButton"]

    func buttons() throws -> [String: NSRect] {
        try controls(Self.buttonRoles)
    }

    /// The button that has the keyboard focus, if any.
    func focusedButtons() throws -> [String: NSRect] {
        try controls(Self.buttonRoles, onlyFocused: true)
    }
}

extension HostedApp {
    /// A mouse wheel that turns in both directions. It counts lines, because macOS ends the
    /// test process for one that counts points, as a trackpad does, and has no window.
    func scroll(at point: NSPoint) throws -> NSEvent {
        let event = try #require(CGEvent(
            scrollWheelEvent2Source: nil, units: .line, wheelCount: 2, wheel1: -5, wheel2: -5, wheel3: 0))
        // It comes with the modifier keys that someone holds down on this Mac right now, and
        // with Shift, macOS turns the wheel sideways, where the grid has nothing to scroll.
        event.flags = []
        // Without a window, AppKit gives the place on the screen, counted from below.
        event.location = .zero
        let top = try #require(NSEvent(cgEvent: event)).locationInWindow.y
        event.location = CGPoint(x: point.x, y: top - point.y)
        return try #require(NSEvent(cgEvent: event))
    }
}
#endif

extension Motion {
    /// A `timeScale` with which something stops right after it began: 200 ms take weeks. With
    /// 10,000 instead, a message comes into view by a pixel within two seconds, which is no
    /// longer than one picture of the window takes on a busy Mac.
    static let stopped = 10_000_000.0
}

/// Fails if a button came, went or moved since `before`, and names each one. A comparison of the two
/// would only say `false` in the log of another Mac.
@MainActor
func expectSameButtons(
    _ now: [String: NSRect], as before: [String: NSRect], _ moment: String,
    sourceLocation: SourceLocation = #_sourceLocation
) {
    func place(_ frame: NSRect?) -> String { frame.map(NSStringFromRect) ?? "not there" }
    let differences = Set(before.keys).union(now.keys).sorted()
        .filter { before[$0] != now[$0] }
        .map { "“\($0)” was \(place(before[$0])) and is \(place(now[$0]))" }
    #expect(differences.isEmpty, "\(moment): \(differences.joined(separator: "; "))", sourceLocation: sourceLocation)
}

/// Runs when `value` is about to change, right after what changes it and before the window can show it.
@MainActor
func onNextChange(of value: () -> some Any, _ action: @escaping @MainActor () -> Void) {
    withObservationTracking { _ = value() } onChange: { Task { @MainActor in action() } }
}

/// Runs in the moment after `value` has changed, before the window can show it. A `Task` would be too late:
/// SwiftUI can draw before it begins.
@available(macOS 27, *)
@MainActor
func rightAfterChange(of value: () -> some Any, _ action: @escaping @MainActor () -> Void) {
    withObservationTracking(options: .didSet) { _ = value() } onChange: { _ in
        // Only the main actor changes the model.
        MainActor.assumeIsolated(action)
    }
}
