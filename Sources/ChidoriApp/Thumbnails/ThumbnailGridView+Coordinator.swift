import AppKit
import SwiftUI
import ChidoriDomain
import ChidoriServices

extension ThumbnailGridView {
    @MainActor
    final class Coordinator: NSObject, NSCollectionViewDataSource, NSCollectionViewDelegate, NSCollectionViewPrefetching {
        private let model: AppModel
        private let ownerID = UUID()
        private let isHorizontal: Bool
        let layout: ThumbnailGridViewLayout
        weak var collectionView: NSCollectionView?
        private var source: PhotoSource?
        private var itemIDs: [Int64] = []
        private var loadedItems = LoadedMediaItems()
        /// What was in view before `reloadData`. Until the next layout, the
        /// collection view has no cells and says that nothing is visible.
        private var itemIDsBeforeReload: [Int64] = []
        /// The selection that the cells show.
        private var selection = MediaSelection()
        /// Where the active item is.
        private(set) var selectedIndexPath: IndexPath?
        /// The photo that an open menu is about although it isn't selected.
        private var outlinedID: Int64? {
            didSet {
                for cell in cells.allObjects {
                    cell.isOutlinedForMenu = isOutlined(cell.representedItemID)
                }
            }
        }
        /// Every cell that exists, also one that AppKit prepared outside the view.
        /// A `weak` table doesn't keep them alive.
        private let cells = NSHashTable<ThumbnailCollectionItem>.weakObjects()
        /// The photos whose thumbnails `updateRequests` asks for next.
        private var newRequests: Set<Int64> = []
        private var updatesRequestsSoon = false
        /// The photos in view that aren't there yet.
        let waiting = WaitingPhotos()
        /// Where the photos are, and everything about scrolling.
        let place: PlaceKeeper
        /// What AppKit asked to load ahead since the last `reloadData`, by position. It says
        /// by position too what it doesn't need anymore.
        private var prefetchedItemIDs: [Int: Int64] = [:]
        private var isTornDown = false
        private var thumbnailSide: Double = ThumbnailGridMetrics.defaultFilmstripSide
        private var snapshotRevision = 0
        /// How many of the model's `placeChanges` this view shows.
        private var seenChanges = 0
        private var unavailableItemIDs: Set<Int64> = []
        /// What the cells call the color labels. `updateNSView` sets it before each update.
        var labels = ColorLabelText.colors
        private var accessibilityLabel = ""
        /// The width of the rows that the model knows about, or soon will.
        private var notedRowWidth: Double = 0

        convenience init(model: AppModel, isHorizontal: Bool = false) {
            self.init(model: model, layout: isHorizontal ? .filmstrip : .grid)
        }

        init(model: AppModel, layout: ThumbnailGridViewLayout) {
            self.model = model
            self.layout = layout
            self.isHorizontal = layout == .filmstrip
            place = PlaceKeeper(model: model, layout: layout)
            super.init()
            // Set only now: before `super.init` is done, Swift lets no closure use `self`.
            place.photos = { [weak self] in
                guard let self else { return PlaceKeeper.Photos() }
                return PlaceKeeper.Photos(
                    itemIDs: self.itemIDs, loadedItems: self.loadedItems,
                    activeID: self.selection.activeID, selectedIndexPath: self.selectedIndexPath)
            }
            place.now = { [waiting] in waiting.now() }
            model.visibleItemIDsByView[ownerID] = { [weak self] in
                self?.visibleItemIDs ?? []
            }
            waiting.onLongWait = { [weak self] in
                guard let self else { return }
                for cell in self.cells.allObjects { self.showLoadingSymbol(in: cell) }
            }
            // Whichever window it is: this one, or one that takes the keys from it.
            for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification] {
                NotificationCenter.default.addObserver(self, selector: #selector(showEmphasis), name: name, object: nil)
            }
        }

        private var visibleItemIDs: [Int64] {
            guard let collectionView else {
                return []
            }
            let visible = collectionView.indexPathsForVisibleItems().compactMap {
                $0.item < itemIDs.count ? itemIDs[$0.item] : nil
            }
            return visible.isEmpty ? itemIDsBeforeReload : visible
        }

        func update(
            source: PhotoSource,
            snapshot: MediaIDSnapshot,
            snapshotRevision: Int = 0,
            loadedItems: LoadedMediaItems,
            unavailableItemIDs: Set<Int64> = [],
            selection: MediaSelection,
            thumbnailSize: Double = ThumbnailGridMetrics.defaultSide,
            accessibilityLabel: String,
            scrollRestore: BrowserScrollRestore? = nil
        ) {
            let revisionChanged = self.snapshotRevision != snapshotRevision
            let sourceChanged = self.source != source
            let countChanged = itemIDs.count != snapshot.count
            let reloads = sourceChanged || countChanged || revisionChanged
            if reloads {
                // The visible positions still belong to the old order here.
                itemIDsBeforeReload = sourceChanged ? [] : visibleItemIDs
            }
            let activeItemChanged = self.selection.activeID != selection.activeID
            let layout = self.layout
            let newSide = ThumbnailGridMetrics.thumbnailSide(
                layout: layout,
                requested: thumbnailSize
            )
            let sideChanged = thumbnailSide != newSide
            let change = PlaceChange(
                photos: !reloads ? nil : sourceChanged ? .newView : model.placeChanges.photosCause(since: seenChanges),
                isAnotherSize: sideChanged,
                activePhoto: activeItemChanged ? model.placeChanges.activePhotoCause(since: seenChanges) : nil)
            seenChanges = model.placeChanges.count
            // Measured before the photos and their size change.
            let before = place.before(change)
            thumbnailSide = newSide
            self.source = source
            self.itemIDs = snapshot.itemIDs
            self.loadedItems = loadedItems
            self.snapshotRevision = snapshotRevision
            self.unavailableItemIDs = unavailableItemIDs
            self.accessibilityLabel = accessibilityLabel
            guard let collectionView else {
                return
            }
            if sideChanged {
                (collectionView.collectionViewLayout as? ThumbnailGridLayout)?.requestedSide = newSide
                (collectionView.collectionViewLayout as? FilmstripLayout)?.side = newSide
            }
            collectionView.setAccessibilityLabel(accessibilityLabel)
            place.scrollRestore = scrollRestore
            if reloads {
                // AppKit asks again for what it still needs, by the new positions.
                prefetchedItemIDs.removeAll()
                self.selection = selection
                collectionView.reloadData()
                resolveSelectionIndex()
                if layout == .grid {
                    model.newPhotos.show(itemIDs, highestOfAll: model.filtering.highestID)
                }
                place.goOn(after: change, from: before)
                return
            }
            show(selection)
            place.goOn(after: change, from: before)
            var missingIDs: [Int64] = []
            let fadesIn = !place.isScrolling
            for indexPath in collectionView.indexPathsForVisibleItems() {
                guard indexPath.item < itemIDs.count,
                      let cell = collectionView.item(at: indexPath) as? ThumbnailCollectionItem else {
                    continue
                }
                let itemID = itemIDs[indexPath.item]
                if !show(itemID, in: cell, fadesIn: fadesIn) {
                    missingIDs.append(itemID)
                }
            }
            if !missingIDs.isEmpty {
                requestItems(for: missingIDs)
            }
        }

        /// Shows what is known about a photo, and asks for its thumbnail if there is none yet.
        ///
        /// - Parameter fadesIn: Whether the photo may fade in if its cell showed that it was loading.
        /// - Returns: False if its details have to be read first.
        private func show(_ itemID: Int64, in cell: ThumbnailCollectionItem, fadesIn: Bool) -> Bool {
            var isKnown = true
            if let item = loadedItems[itemID] {
                let state = model.thumbnails[itemID]
                cell.configure(item: item, state: state, labels: labels, layout: layout, fadesIn: fadesIn)
                if needsRequest(itemID, in: state) {
                    requestThumbnail(for: itemID)
                }
            } else if unavailableItemIDs.contains(itemID) {
                cell.configureUnavailable(itemID: itemID, layout: layout)
            } else {
                cell.configurePlaceholder(itemID: itemID, layout: layout)
                isKnown = false
            }
            if cell.isWaiting {
                waiting.begin(itemID)
                showLoadingSymbol(in: cell)
            } else {
                waiting.end(itemID)
            }
            return isKnown
        }

        /// A cell that the photo gets after a refresh has the symbol at once, if the one before had it.
        private func showLoadingSymbol(in cell: ThumbnailCollectionItem) {
            cell.showsLoadingSymbol = cell.representedItemID.map(waiting.isWaitingLong) ?? false
        }

        /// Tells the model how wide the rows are, which decides about the sizes to
        /// choose from. Later, because SwiftUI may be updating its views now.
        func noteRowWidth(_ width: Double) {
            guard width > 0, width != notedRowWidth else {
                return
            }
            notedRowWidth = width
            let model = self.model
            Task { @MainActor in
                model.gridWidth = width
            }
        }

        private func resolveSelectionIndex() {
            if let activeID = selection.activeID,
               let itemIndex = itemIDs.firstIndex(of: activeID) {
                selectedIndexPath = IndexPath(item: itemIndex, section: 0)
                return
            }
            selectedIndexPath = nil
            if !selection.isEmpty {
                let model = self.model
                Task { @MainActor in
                    model.selectItem(nil)
                }
            }
        }

        /// Shows a changed selection in the cells, without scrolling.
        private func show(_ selection: MediaSelection) {
            guard self.selection != selection else {
                return
            }
            let activeItemChanged = self.selection.activeID != selection.activeID
            self.selection = selection
            if activeItemChanged {
                resolveSelectionIndex()
            }
            for cell in cells.allObjects {
                cell.selectionState = cell.representedItemID.map(selectionState) ?? .none
            }
        }

        /// Shows the selection in blue if the keys go to the photos in this view, or else in gray.
        @objc func showEmphasis() {
            let isEmphasized = collectionView?.isEmphasized == true
            for cell in cells.allObjects {
                cell.isEmphasized = isEmphasized
            }
        }

        private func selectionState(of itemID: Int64) -> ThumbnailCollectionItem.SelectionState {
            guard selection.contains(itemID) else {
                return .none
            }
            // A single one needs no mark to tell it from others.
            return selection.count > 1 && selection.activeID == itemID ? .active : .selected
        }

        /// For VoiceOver: the cells of selected items that exist now.
        var selectedCellViews: [NSView] {
            cells.allObjects.filter { $0.selectionState != .none && $0.view.window != nil }.map(\.view)
        }

        // MARK: - Selecting

        // Clicks and keys never arrive while SwiftUI updates its views, so these
        // change the model at once. They also show the change here, so that the
        // next update finds nothing new and doesn't scroll. Only the other view
        // scrolls to the active item.

        /// - Parameter indexPath: The clicked item, or nil for the space around them.
        func click(_ indexPath: IndexPath?, modifiers: NSEvent.ModifierFlags) {
            let isPlain = modifiers.isDisjoint(with: [.shift, .command])
            guard let indexPath, indexPath.item < itemIDs.count else {
                if isPlain {
                    clearSelection()
                }
                return
            }
            click(itemID: itemIDs[indexPath.item], modifiers: modifiers)
        }

        private func click(itemID: Int64, modifiers: NSEvent.ModifierFlags) {
            if modifiers.contains(.shift) {
                model.extendSelection(to: itemID)
            } else if modifiers.contains(.command) {
                model.toggleItem(itemID)
            } else {
                model.chooseItem(itemID)
            }
            show(model.selection)
        }

        func openLoupe() {
            model.openLoupe()
        }

        /// What the user sees when they click. If any of it is different soon after, they have gone on.
        struct PlaceOfClick: Equatable {
            let folderOpened: Int
            let selection: MediaSelection
            let isLoupeOpen: Bool
        }

        var placeOfClick: PlaceOfClick {
            PlaceOfClick(
                folderOpened: model.selectionGeneration, selection: model.selection, isLoupeOpen: model.loupe != nil)
        }

        /// What a click on a photo's badge does, besides selecting the photo.
        func showKeywords() {
            model.openKeywording()
        }

        func performPhotoKey(_ event: NSEvent) -> Bool {
            model.performPhotoKey(event)
        }

        enum Direction {
            case left, right, up, down
        }

        /// Selects the photo beside the active one. With `extending`, it moves the
        /// end of the range that starts at the active one.
        func move(_ direction: Direction, extending: Bool) {
            guard let collectionView else {
                return
            }
            let target: Int
            let start = extending ? model.selection.rangeEndID ?? model.selection.activeID : model.selection.activeID
            if let start, let index = itemIDs.firstIndex(of: start) {
                guard let neighbor = neighbor(of: index, direction) else {
                    return
                }
                target = neighbor
            } else {
                // Without a selection, the keys begin with what the user sees.
                guard let first = place.currentScrollAnchor() else {
                    return
                }
                target = first.index
            }
            if extending {
                model.extendSelection(to: itemIDs[target])
            } else {
                model.selectItem(itemIDs[target])
            }
            show(model.selection)
            // As little as needed. macOS leaves out what the toolbars cover.
            if let cell = collectionView.layoutAttributesForItem(at: IndexPath(item: target, section: 0)),
               collectionView.scrollToVisible(cell.frame) {
                place.userDidScroll()
            }
        }

        private func neighbor(of index: Int, _ direction: Direction) -> Int? {
            let last = itemIDs.count - 1
            switch direction {
            case .left:
                return index > 0 ? index - 1 : nil
            case .right:
                return index < last ? index + 1 : nil
            case .up:
                return columnCount.flatMap { index >= $0 ? index - $0 : nil }
            case .down:
                // The last row can be too short to have a photo right below.
                return columnCount.flatMap { index / $0 < last / $0 ? min(index + $0, last) : nil }
            }
        }

        /// How many photos are in a row, or nil in the filmstrip.
        private var columnCount: Int? {
            guard !isHorizontal, let collectionView, let layout = collectionView.collectionViewLayout,
                  let first = layout.layoutAttributesForItem(at: IndexPath(item: 0, section: 0)) else {
                return nil
            }
            let row = NSRect(x: 0, y: first.frame.midY, width: collectionView.bounds.width, height: 1)
            return max(1, layout.layoutAttributesForElements(in: row).count)
        }

        /// Selects the whole view. Without an active photo, the first one that the
        /// user sees becomes it.
        func selectAll() {
            model.selectAllItems(activating: place.currentScrollAnchor()?.anchor.itemID)
            show(model.selection)
        }

        /// Returns whether something was selected.
        @discardableResult
        func clearSelection() -> Bool {
            guard !model.selection.isEmpty else {
                return false
            }
            model.selectItem(nil)
            show(model.selection)
            return true
        }

        func tearDown() {
            NotificationCenter.default.removeObserver(self)
            isTornDown = true
            waiting.stop()
            place.stop()
            let model = self.model
            let ownerID = self.ownerID
            Task { @MainActor in
                for itemID in model.thumbnails.requests.priorities(for: ownerID).keys {
                    model.thumbnails.cancelRequest(for: itemID, owner: ownerID)
                }
            }
            model.visibleItemIDsByView.removeValue(forKey: ownerID)
        }

        func numberOfSections(in collectionView: NSCollectionView) -> Int {
            1
        }

        func collectionView(
            _ collectionView: NSCollectionView,
            numberOfItemsInSection section: Int
        ) -> Int {
            itemIDs.count
        }

        func collectionView(
            _ collectionView: NSCollectionView,
            itemForRepresentedObjectAt indexPath: IndexPath
        ) -> NSCollectionViewItem {
            guard let cell = collectionView.makeItem(
                withIdentifier: ThumbnailCollectionItem.identifier,
                for: indexPath
            ) as? ThumbnailCollectionItem,
                  indexPath.item < itemIDs.count else {
                return NSCollectionViewItem()
            }
            let itemID = itemIDs[indexPath.item]
            cells.add(cell)
            // It is in view now, and goes on loading for as long as it is.
            prefetchedItemIDs.removeValue(forKey: indexPath.item)
            cell.isEmphasized = collectionView.isEmphasized
            cell.selectionState = selectionState(of: itemID)
            cell.isOutlinedForMenu = isOutlined(itemID)
            cell.onAccessibilityMenu = { [weak self] itemID in
                self?.makeContextMenu(forItem: itemID)
            }
            cell.onAccessibilityClick = { [weak self] itemID, modifiers in
                self?.click(itemID: itemID, modifiers: modifiers)
            }
            cell.model = model
            let isKnown = show(itemID, in: cell, fadesIn: false)
            if loadedItems[itemID] != nil {
                model.noteItemShown(itemID)
                if loadedItems.needsReading(itemID) {
                    requestItems(for: [itemID])
                }
            } else if !isKnown {
                requestItems(for: [itemID])
            }
            return cell
        }

        func collectionView(
            _ collectionView: NSCollectionView,
            didEndDisplaying item: NSCollectionViewItem,
            forRepresentedObjectAt indexPath: IndexPath
        ) {
            (item as? ThumbnailCollectionItem)?.releasePicture()
            // `reloadData` causes this for every cell, and then most photos get another one.
            updateRequestsAfterLayout()
        }

        func collectionView(
            _ collectionView: NSCollectionView,
            prefetchItemsAt indexPaths: [IndexPath]
        ) {
            var missingIDs: [Int64] = []
            for indexPath in indexPaths where indexPath.item < itemIDs.count {
                let itemID = itemIDs[indexPath.item]
                prefetchedItemIDs[indexPath.item] = itemID
                if loadedItems[itemID] != nil {
                    requestThumbnail(for: itemID)
                    if loadedItems.needsReading(itemID) {
                        missingIDs.append(itemID)
                    }
                } else if !unavailableItemIDs.contains(itemID) {
                    missingIDs.append(itemID)
                }
            }
            if !missingIDs.isEmpty {
                requestItems(for: missingIDs)
            }
        }

        func collectionView(
            _ collectionView: NSCollectionView,
            cancelPrefetchingForItemsAt indexPaths: [IndexPath]
        ) {
            for indexPath in indexPaths {
                guard let itemID = prefetchedItemIDs.removeValue(forKey: indexPath.item) else {
                    continue
                }
                let model = self.model
                let ownerID = self.ownerID
                Task { @MainActor in
                    model.thumbnails.cancelRequest(for: itemID, priority: .prefetch, owner: ownerID)
                }
            }
        }

        /// Builds the item context menu for the row or cell under the pointer.
        ///
        /// Right-clicking one of the selected items makes it the active one, so the toolbar is
        /// about the same one. Any other item gets a menu of its own, and the selection stays.
        func makeContextMenu(for indexPath: IndexPath?) -> NSMenu? {
            guard let indexPath, indexPath.item < itemIDs.count else {
                return nil
            }
            return makeContextMenu(forItem: itemIDs[indexPath.item])
        }

        private func makeContextMenu(forItem itemID: Int64) -> NSMenu {
            if model.selection.contains(itemID) {
                click(itemID: itemID, modifiers: [])
            }
            return model.makePhotoMenu(for: itemID, loadedItems[itemID]) { [weak self] in
                self?.select($0)
            }
        }

        private func select(_ itemID: Int64) {
            model.selectItem(itemID)
            show(model.selection)
        }

        func menuWillOpen(_ menu: NSMenu) {
            guard let photos = Self.photos(in: menu), !photos.areSelected else {
                return
            }
            outlinedID = photos.selection.activeID
            Announcement.post(photos.announcement)
        }

        func menuDidClose(_ menu: NSMenu) {
            if Self.photos(in: menu) != nil {
                outlinedID = nil
            }
        }

        /// Nil for the submenu with the labels, which opens and closes while the menu is open.
        private static func photos(in menu: NSMenu) -> PhotosInMenu? {
            (menu as? NSHostingMenu<MediaItemMenuItems>)?.rootView.photos
        }

        private func isOutlined(_ itemID: Int64?) -> Bool {
            itemID != nil && itemID == outlinedID
        }

        /// Scrolls the active photo into view, as little as needed, for a menu that a key opens.
        ///
        /// - Returns: The part of its cell that can be seen, or nil if no photo is active.
        func showActiveCell() -> NSRect? {
            guard let collectionView, let selectedIndexPath,
                  let cell = collectionView.layoutAttributesForItem(at: selectedIndexPath)?.frame else {
                return nil
            }
            collectionView.scrollToVisible(cell)
            // Otherwise the cell isn't there yet, and AppKit finds no photo at its place.
            collectionView.layoutSubtreeIfNeeded()
            return cell.intersection(collectionView.visibleRect)
        }

        /// The collection view may call these from inside a SwiftUI update or
        /// layout pass; hop to the next main-actor turn before mutating
        /// observable model state to avoid modifying state during view update.
        private func requestItems(for itemIDs: [Int64]) {
            let uniqueIDs = Array(Set(itemIDs))
            let model = self.model
            Task { @MainActor in
                model.loadItemsIfNeeded(ids: uniqueIDs)
            }
        }

        // MARK: - Thumbnail requests

        // A request belongs to a photo and not to its cell. AppKit takes the cells away and
        // hands out others whenever it likes, such as at each `reloadData`. So nothing here
        // ends a request at once. Once AppKit is done, `updateRequests` compares what is in
        // view with what this view is waiting for. The model knows the latter.

        /// Whether this view has to ask for a photo in view. Also if another view is loading
        /// it, because that one may stop.
        private func needsRequest(_ itemID: Int64, in state: ThumbnailState?) -> Bool {
            state == nil || state == .loading && model.thumbnails.requests.priority(of: itemID, for: ownerID) != .visible
        }

        private func requestThumbnail(for itemID: Int64) {
            newRequests.insert(itemID)
            updateRequestsAfterLayout()
        }

        /// Calls `updateRequests` on the main actor's next turn. The collection view may ask
        /// from inside a SwiftUI update or a layout pass, where the model mustn't change.
        private func updateRequestsAfterLayout() {
            guard !updatesRequestsSoon else {
                return
            }
            updatesRequestsSoon = true
            Task { @MainActor [weak self] in
                self?.updateRequests()
            }
        }

        /// Asks for the thumbnails that this view needs now, and gives up those it doesn't.
        private func updateRequests() {
            // After `reloadData` there are no cells until the next layout.
            collectionView?.layoutSubtreeIfNeeded()
            updatesRequestsSoon = false
            guard !isTornDown else {
                return
            }
            let shown = Set(cells.allObjects.compactMap(\.representedItemID))
            let prefetched = Set(prefetchedItemIDs.values)
            for itemID in newRequests where shown.contains(itemID) || prefetched.contains(itemID) {
                model.requestThumbnail(
                    forItemID: itemID, priority: shown.contains(itemID) ? .visible : .prefetch, owner: ownerID)
            }
            newRequests.removeAll()
            waiting.keep(only: shown)
            let unseen = model.thumbnails.requests.priorities(for: ownerID).filter { !shown.contains($0.key) }
            guard !unseen.isEmpty else {
                return
            }
            let near = itemIDsNearView()
            for (itemID, priority) in unseen
            where priority == .visible || !prefetched.contains(itemID) && !near.contains(itemID) {
                model.thumbnails.cancelRequest(for: itemID, owner: ownerID)
            }
        }

        /// The photos in view, and as many before and after them.
        ///
        /// After `reloadData`, AppKit no longer knows what it asked to load ahead, and never
        /// says that it doesn't need it. What is still near goes on.
        private func itemIDsNearView() -> Set<Int64> {
            let inView = collectionView?.indexPathsForVisibleItems().map(\.item) ?? []
            guard let first = inView.min(), let last = inView.max() else {
                return []
            }
            let count = last - first + 1
            return Set(itemIDs[(first - count ..< last + count + 1).clamped(to: itemIDs.indices)])
        }
    }
}

// MARK: - Scrolling and keeping the place

/// Keeps the photos of the grid or the filmstrip where they are, and scrolls to where they go.
///
/// `PlaceAfterChange` decides where that is, and `ScrollLimits` how far the grid may be scrolled.
/// Neither knows a view. This type measures the view for them, scrolls it, and tells the model
/// which place the user scrolled to.
///
/// It is a class and not a `struct`, because AppKit tells it when the user scrolls or the view gets
/// another size. `NotificationCenter` does that by calling a method by its name, a *selector*, which
/// comes from Objective-C. So those methods are `@objc`, and the class inherits from `NSObject`,
/// from which all classes of AppKit descend.
///
/// It doesn't know the coordinator, only the scroll view and a closure that tells its photos. So a
/// test needs a scroll view with a list, but no window.
@MainActor
final class PlaceKeeper: NSObject {
    /// What it has to know about the photos in the view.
    struct Photos {
        /// All of them in their order.
        var itemIDs: [Int64] = []
        /// The details of those that were read.
        var loadedItems: LoadedMediaItems?
        var activeID: Int64?
        /// Where the active one is. Nil also if it isn't among them.
        var selectedIndexPath: IndexPath?
    }

    private let model: AppModel
    private let layout: ThumbnailGridViewLayout
    /// The photos in the view now. It asks each time and keeps no copy, which could be out of date
    /// when AppKit scrolls in the middle of an update.
    var photos: () -> Photos = { Photos() }
    /// The time. A variable, so that a test can have a clock of its own.
    var now: () -> ContinuousClock.Instant = { .now }
    /// `weak`, because the scroll view belongs to its window.
    private weak var scrollView: NSScrollView?
    private var collectionView: NSCollectionView? { scrollView?.documentView as? NSCollectionView }
    /// When the user scrolled last.
    private var lastScrolled: ContinuousClock.Instant?
    /// Whether the app scrolls or lays out the grid, which isn't the user's scrolling. In a
    /// wider window a message has fewer lines, and while `cover` lays the grid out for that,
    /// `keepPhotosInView` scrolls it for the new width. So that one puts back the value that it
    /// found.
    private var isApplyingScrollRestore = false
    /// How far down the grid was scrolled when it was last scrolled in any direction.
    private var lastScrollHeight: CGFloat?
    /// The noted place that the model wants shown.
    var scrollRestore: BrowserScrollRestore?
    /// The last one that this view showed.
    private var lastScrollRestoreToken: Int?
    /// How wide the rows were (`rowWidth`) when the last scroll anchor was noted or
    /// applied. With another width, the photos are in other rows.
    private var anchoredWidth: CGFloat = 0
    /// Where the noted photo was found last.
    private var lastNotedIndex: Int?
    /// A new view has no size yet and can't scroll to the selection.
    private var revealsSelectionOnceSized = false
    /// How much taller the grid is, because the filmstrip gave way to the bars.
    private var gainedAtBottom = 0.0
    /// The same after the next layout.
    private var nextGainedAtBottom = 0.0
    /// Set if bars came or went while the grid couldn't show the noted place, such as with
    /// smaller thumbnails that all fit. The photos stay there too, and the place stays noted.
    private var barsAtOtherPlace: BarsOverGrid?
    /// The grid has just taken the place of Loupe view.
    private var showsActiveItemOnceCovered = false

    init(model: AppModel, layout: ThumbnailGridViewLayout) {
        self.model = model
        self.layout = layout
    }

    /// Hears nothing about the view anymore.
    func stop() {
        NotificationCenter.default.removeObserver(self)
    }

    /// Whether the user is scrolling. A wheel or a held key does it in steps, and it goes on between
    /// them.
    var isScrolling: Bool {
        lastScrolled.map { now() - $0 < .milliseconds(200) } ?? false
    }

    /// The trackpad, the mouse and the scroll bar come here, also while a flick runs out.
    @objc func userDidScroll() {
        lastScrolled = now()
    }

    /// Starts observing bounds and frame changes so user scrolling reports
    /// the visible anchor and scroll restores retry once geometry exists.
    func observeScroll(in scrollView: NSScrollView) {
        self.scrollView = scrollView
        (scrollView.contentView as? ThumbnailClipView)?.limits = { [weak self] in self?.gridLimits(height: $0) }
        scrollView.contentView.postsBoundsChangedNotifications = true
        scrollView.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(clipViewBoundsDidChange(_:)),
            name: NSView.boundsDidChangeNotification,
            object: scrollView.contentView
        )
        // Unlike the first one, this isn't about what the app scrolls or AppKit lays out.
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(userDidScroll),
            name: NSScrollView.didLiveScrollNotification,
            object: scrollView
        )
        // Its width also changes without the scroll view's, for a scroll bar.
        scrollView.contentView.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(clipViewFrameDidChange(_:)),
            name: NSView.frameDidChangeNotification,
            object: scrollView.contentView
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(scrollViewFrameDidChange(_:)),
            name: NSView.frameDidChangeNotification,
            object: scrollView
        )
    }

    /// Bars cover so much of the grid's upper edge from now on. No photo moves: a message
    /// covers a part of the first row until the user scrolls there.
    ///
    /// - Parameter gainedAtBottom: How much taller the grid gets in the layout that follows,
    ///   because the filmstrip gives way to them.
    func cover(_ top: Double, gainedAtBottom: Double = 0) {
        nextGainedAtBottom = gainedAtBottom
        // Until the grid has its new height, the photos may be where either one allows.
        self.gainedAtBottom = max(self.gainedAtBottom, gainedAtBottom)
        guard let scrollView, scrollView.additionalSafeAreaInsets.top != top else {
            return
        }
        let clip = scrollView.contentView
        guard clip.bounds.height > 0, !hasPendingScrollRestore else {
            // A new view, which begins below them, or goes to the noted place as soon as
            // there is room for them.
            scrollView.additionalSafeAreaInsets.top = top
            return
        }
        // A view that nobody scrolled has noted no place yet. This is the last chance to
        // tell where it was.
        if model.browserScrollAnchors[.grid] == nil {
            noteScrollAnchor(isScrolled: false)
        }
        if gridLimits?.wasAllowed(at: clip.bounds.minY) == false {
            barsAtOtherPlace = bars
        }
        let origin = clip.bounds.origin
        let width = rowWidth
        // What AppKit scrolls on the way isn't the user's doing.
        isApplyingScrollRestore = true
        defer { isApplyingScrollRestore = false }
        scrollView.additionalSafeAreaInsets.top = top
        // AppKit scrolls along with the space that it makes for the bars.
        scrollView.layoutSubtreeIfNeeded()
        if rowWidth != width {
            // The window has another width too. So the photos are in other rows, and the
            // former place would show photos far away.
            goToNotedPhoto()
        } else if clip.bounds.origin != origin {
            clip.setBoundsOrigin(origin)
            scrollView.reflectScrolledClipView(clip)
        }
    }

    /// How much the bars cover at the upper edge. A new view has no `contentInsets` before
    /// its first layout, and then macOS scrolls along with them.
    private var coveredAtTop: Double {
        scrollView.map { Double($0.additionalSafeAreaInsets.top) } ?? 0
    }

    private var bars: BarsOverGrid { BarsOverGrid(covered: coveredAtTop, gained: gainedAtBottom) }

    /// The bars when the user scrolled to the place of the grid. A view that has no place
    /// yet, or gets the one from the last session, begins below those of now.
    private var barsAtPlace: BarsOverGrid {
        let isNew = model.browserScrollAnchors[.grid] == nil
            || hasPendingScrollRestore && scrollRestore?.cause == .newView
        return isNew ? bars : model.barsAtGridAnchor
    }

    /// The noted place of the grid, measured from what the bars leave now. They may have
    /// come or gone since the user scrolled there, and the photos stayed where they were.
    private func inPlace(_ anchor: BrowserScrollAnchor) -> BrowserScrollAnchor {
        layout == .grid ? anchor.moved(by: barsAtPlace.covered - coveredAtTop) : anchor
    }

    /// How far the grid may be scrolled now.
    private var gridLimits: ScrollLimits? {
        scrollView.flatMap { gridLimits(height: $0.contentView.bounds.height) }
    }

    /// The same if the grid has another height, with what is covered.
    private func gridLimits(height: CGFloat) -> ScrollLimits? {
        guard layout == .grid, let scrollView, let collectionView else {
            return nil
        }
        let insets = scrollView.contentInsets
        let now = ScrollLimits.Room(covered: insets.top, length: height)
        let before = barsAtOtherPlace ?? barsAtPlace
        return ScrollLimits(
            contentLength: Self.contentSize(of: collectionView).height,
            coveredAfter: insets.bottom,
            now: now,
            atPlace: ScrollLimits.Room(
                covered: now.covered + before.covered - bars.covered,
                length: now.length + before.gained - bars.gained))
    }

    @objc private func clipViewBoundsDidChange(_ notification: Notification) {
        (collectionView as? ThumbnailCollectionView)?.cellsInView.checkSoon()
        // While the sidebar comes, AppKit scrolls the grid sideways and back. The user can't do that.
        let height = scrollView?.contentView.bounds.minY
        let isSideways = layout == .grid && height == lastScrollHeight
        lastScrollHeight = height
        if hasPendingScrollRestore {
            attemptPendingScrollRestore()
        } else if !isApplyingScrollRestore, !isSideways {
            noteScrollAnchor(isScrolled: true)
            seeNewPhotos(isScrolled: true)
        }
    }

    @objc private func clipViewFrameDidChange(_ notification: Notification) {
        keepPhotosInView()
    }

    private var hasPendingScrollRestore: Bool {
        scrollRestore.map { $0.token != lastScrollRestoreToken } ?? false
    }

    /// How wide the rows of the grid are, or the view of the filmstrip. A permanent scroll bar
    /// that comes or goes changes the width of the view but not of the rows, which always
    /// leave room for one. So the photos stay in their rows and needn't go anywhere.
    private var rowWidth: CGFloat {
        let width = scrollView?.contentView.bounds.width ?? 0
        return (collectionView?.collectionViewLayout as? ThumbnailGridLayout)?.rowWidth(in: width) ?? width
    }

    /// Remembers which photo is at the top, unless the width just changed. Then
    /// `keepPhotosInView` still needs the photo from before.
    ///
    /// - Parameter isScrolled: Whether this is another place, and not only other photos in
    ///   the same one. The next time that chidori opens, a message that came meanwhile is
    ///   gone. So the place counts from what was covered when the user scrolled there.
    private func noteScrollAnchor(isScrolled: Bool) {
        guard !hasPendingScrollRestore, !photos().itemIDs.isEmpty, let scrollView else {
            return
        }
        let width = rowWidth
        var before = barsAtPlace
        if let limits = gridLimits,
           isScrolled || barsAtOtherPlace != nil || !limits.wasAllowed(at: scrollView.contentView.bounds.minY) {
            let room = limits.room(at: scrollView.contentView.bounds.minY)
            before.covered = bars.covered + Double(room.covered - limits.now.covered)
            before.gained = bars.gained + Double(room.length - limits.now.length)
        }
        guard layout == .filmstrip || anchoredWidth == 0 || anchoredWidth == width,
              let anchor = currentScrollAnchor(below: before.covered)?.anchor else {
            return
        }
        anchoredWidth = width
        if layout == .grid {
            model.barsAtGridAnchor = before
            barsAtOtherPlace = nil
        }
        model.recordScrollAnchor(anchor, for: layout)
    }

    /// With another width, the grid has more or fewer photos in a row, but macOS
    /// keeps the scroll position. Far down in a large folder, that would show
    /// photos hundreds away. This scrolls to the last noted photo instead.
    ///
    /// The noted photo stays the same until the user scrolls. So hiding the
    /// sidebar and showing it again ends where it began, and scrolling while it
    /// slides isn't undone by its next step. The same goes for the size slider.
    private func keepPhotosInView() {
        guard !hasPendingScrollRestore, let scrollView,
              let grid = collectionView?.collectionViewLayout as? ThumbnailGridLayout else {
            return
        }
        let width = rowWidth
        guard width > 0, width != anchoredWidth else {
            return
        }
        let isFirstWidth = anchoredWidth == 0
        // Set first, because scrolling can change the width of the view and come back here.
        anchoredWidth = width
        // The first width of a new view moves nothing.
        guard !isFirstWidth else {
            return
        }
        // What AppKit scrolls on the way isn't the user's doing.
        let wasApplying = isApplyingScrollRestore
        isApplyingScrollRestore = true
        // The layout goes by the width of the collection view, which AppKit changes only later. While
        // the sidebar comes, it even makes that narrower for a moment than the grid is in the end,
        // and then the noted photo would be in a row far below.
        grid.hold(width: scrollView.contentView.bounds.width) { goToNotedPhoto() }
        isApplyingScrollRestore = wasApplying
    }

    /// Shows the photo again that was at the top when the user scrolled last. With another
    /// width it is in another row.
    private func goToNotedPhoto() {
        let change = PlaceChange(isAnotherSize: true)
        go(to: PlaceAfterChange.place(after: change, from: before(change), to: placeNow))
    }

    // MARK: - Where the photos are after a change

    // `PlaceAfterChange` decides that. Here is only what it needs to know about the view,
    // and how to scroll there.

    /// What is in view, as far as it matters for this change.
    func before(_ change: PlaceChange) -> PlaceAfterChange.Before {
        let photos = photos()
        var before = PlaceAfterChange.Before(layout: layout, order: photos.itemIDs, activeID: photos.activeID)
        guard PlaceAfterChange.keepsPhotos(after: change, in: layout) else {
            return before
        }
        if layout == .grid, change.photos == nil {
            // Only this one counts, and every step of resizing the window comes here.
            before.notedIndex = model.browserScrollAnchors[.grid].flatMap { notedIndex(of: $0.itemID) }
            return before
        }
        before.middle = Double((scrollView?.contentView.bounds.width ?? 0) / 2)
        before.photos = layout == .filmstrip ? filmstripPhotosInView() : gridPhotosInView()
        before.isAtStart = isAtStart
        return before
    }

    private var placeNow: PlaceAfterChange.Now {
        let photos = photos()
        return PlaceAfterChange.Now(
            order: photos.itemIDs, activeID: photos.activeID, activeIndex: photos.selectedIndexPath?.item,
            isLoupeOpen: model.loupe != nil, isReturning: hasPendingScrollRestore)
    }

    /// Goes to where the photos are after a change, once the view has the new ones.
    ///
    /// - Parameter before: What `before(_:)` returned, called while the view still had the former ones.
    func goOn(after change: PlaceChange, from before: PlaceAfterChange.Before) {
        let place = PlaceAfterChange.place(after: change, from: before, to: placeNow)
        if place == .stay, photos().itemIDs.count < before.order.count {
            stayAsFarAsPossible()
        }
        go(to: place, showingWhole: change.isAnotherSize)
        attemptPendingScrollRestore()
        if change.photos != nil {
            // The photos on screen can be others now, without any scrolling.
            noteScrollAnchor(isScrolled: false)
        }
    }

    /// - Parameter showingWhole: Moves a photo in the filmstrip that would be cut off where
    ///   it is kept. Another size moves the photos anyway, but a refresh doesn't.
    private func go(to place: PlaceAfterChange.Place, showingWhole: Bool = false) {
        guard let scrollView, let collectionView else {
            return
        }
        // The layout is brought up to date first. After `reloadData` it knows no items until then.
        switch place {
        case .stay:
            break
        case let .keep(index, distance) where layout == .filmstrip:
            collectionView.layoutSubtreeIfNeeded()
            keepInFilmstrip(index, at: distance, showingWhole: showingWhole, collectionView, scrollView)
        case let .keep(index, distance):
            keepInGrid(index, at: distance, below: coveredAtTop, collectionView, scrollView)
        case let .noted(index):
            if let anchor = model.browserScrollAnchors[layout] {
                barsAtOtherPlace = nil
                keepInGrid(index, at: anchor.offsetY, below: barsAtPlace.covered, collectionView, scrollView)
            }
        case .show:
            collectionView.layoutSubtreeIfNeeded()
            // Always the active photo. A view without a size remembers to show it.
            revealSelection()
        }
        seeNewPhotos(isScrolled: false)
    }

    // MARK: - New photos above

    /// Tells which photos the user sees now, and with that how many new ones are above.
    ///
    /// - Parameter isScrolled: Whether the user went there.
    private func seeNewPhotos(isScrolled: Bool) {
        // On the way to another place, nobody has seen these yet.
        guard layout == .grid, model.newPhotos.hasNews, !hasPendingScrollRestore, !showsActiveItemOnceCovered else {
            return
        }
        let inView = gridPhotosInView().map(\.index)
        // In a low window, all can be less than half in view.
        guard let first = inView.min() ?? currentScrollAnchor()?.index else {
            return
        }
        model.newPhotos.see(first...(inView.max() ?? first), isScrolled: isScrolled)
    }

    /// Leaves the grid where it is after photos went, or brings it to its start or end if
    /// too few are left. AppKit alone would take that for photos that bounce, and
    /// leave a space there that belonged to others.
    private func stayAsFarAsPossible() {
        guard layout == .grid, !hasPendingScrollRestore, let scrollView, let collectionView,
              scrollView.contentView.bounds.height > 0 else {
            return
        }
        let clip = scrollView.contentView
        let origin = clip.bounds.origin
        // What AppKit scrolls on the way isn't the user's doing.
        isApplyingScrollRestore = true
        defer { isApplyingScrollRestore = false }
        collectionView.layoutSubtreeIfNeeded()
        let y = gridLimits?.nearest(to: origin.y) ?? origin.y
        if clip.bounds.minY != y {
            clip.scroll(to: NSPoint(x: origin.x, y: y))
            scrollView.reflectScrolledClipView(clip)
        }
    }

    /// Puts a photo where it was, this far below the bars when they covered so much. It was
    /// at least half in view then, whatever covers it now.
    private func keepInGrid(
        _ index: Int, at distance: Double, below covered: Double,
        _ collectionView: NSCollectionView, _ scrollView: NSScrollView
    ) {
        // What AppKit scrolls on the way isn't the user's doing.
        isApplyingScrollRestore = true
        defer { isApplyingScrollRestore = false }
        collectionView.layoutSubtreeIfNeeded()
        guard let cell = collectionView.layoutAttributesForItem(at: IndexPath(item: index, section: 0))?.frame else {
            return
        }
        let place = BrowserScrollAnchor(
            itemID: photos().itemIDs[index],
            // Photos move to other columns, but the grid doesn't scroll sideways.
            offsetX: Double(cell.minX - Self.uncoveredRect(of: scrollView).minX),
            // In a smaller cell, the same distance could put it out of view.
            offsetY: max(distance, -Double(cell.height) / 2) + covered - coveredAtTop)
        _ = scroll(to: place, ofItem: index, in: collectionView, scrollView)
    }

    /// Puts the middle of a photo this far from the left edge of the view.
    private func keepInFilmstrip(
        _ index: Int, at distance: Double, showingWhole: Bool,
        _ collectionView: NSCollectionView, _ scrollView: NSScrollView
    ) {
        guard let filmstrip = collectionView.collectionViewLayout as? FilmstripLayout,
              let cell = filmstrip.layoutAttributesForItem(at: IndexPath(item: index, section: 0))?.frame else {
            return
        }
        let clip = scrollView.contentView
        Self.growToContent(collectionView, in: clip)
        let x = cell.midX - distance
        clip.scroll(to: Self.clampedScrollOrigin(
            NSPoint(
                x: showingWhole ? max(min(x, cell.minX), cell.maxX - clip.bounds.width) : x,
                y: clip.bounds.minY),
            clipSize: clip.bounds.size,
            documentSize: filmstrip.collectionViewContentSize,
            insets: NSEdgeInsets()
        ))
        scrollView.reflectScrolledClipView(clip)
    }

    /// Whether the user is at the start. That isn't at zero where a toolbar covers the photos.
    private var isAtStart: Bool {
        guard let scrollView else {
            return false
        }
        let origin = scrollView.contentView.bounds.origin
        return gridLimits?.isAtStart(origin.y) ?? (origin.x <= 0.5 - scrollView.contentInsets.left)
    }

    private func filmstripPhotosInView() -> [PlaceAfterChange.Before.Photo] {
        guard let filmstrip = collectionView?.collectionViewLayout as? FilmstripLayout,
              let bounds = scrollView?.contentView.bounds else {
            return []
        }
        let itemIDs = photos().itemIDs
        return filmstrip.layoutAttributesForElements(in: bounds).compactMap { cell in
            cell.indexPath.flatMap { path in
                path.item < itemIDs.count ? PlaceAfterChange.Before.Photo(
                    itemID: itemIDs[path.item], index: path.item,
                    distance: Double(cell.frame.midX - bounds.minX)) : nil
            }
        }
    }

    /// The photos that are at least half in the part that no toolbar covers.
    private func gridPhotosInView() -> [PlaceAfterChange.Before.Photo] {
        guard let scrollView, let collectionView else {
            return []
        }
        let itemIDs = photos().itemIDs
        let uncovered = Self.uncoveredRect(of: scrollView)
        return (collectionView.collectionViewLayout?.layoutAttributesForElements(in: uncovered) ?? [])
            .compactMap { cell in
                guard let index = cell.indexPath?.item, index < itemIDs.count,
                      uncovered.contains(NSPoint(x: cell.frame.midX, y: cell.frame.midY)) else {
                    return nil
                }
                return PlaceAfterChange.Before.Photo(
                    itemID: itemIDs[index], index: index,
                    distance: Double(cell.frame.minY - uncovered.minY))
            }
    }

    /// Looks through all photos only once for each noted one, and not again at
    /// every step while the window is resized.
    private func notedIndex(of itemID: Int64) -> Int? {
        let itemIDs = photos().itemIDs
        if let lastNotedIndex, lastNotedIndex < itemIDs.count, itemIDs[lastNotedIndex] == itemID {
            return lastNotedIndex
        }
        lastNotedIndex = itemIDs.firstIndex(of: itemID)
        return lastNotedIndex
    }

    @objc private func scrollViewFrameDidChange(_ notification: Notification) {
        gainedAtBottom = nextGainedAtBottom
        attemptPendingScrollRestore()
        if revealsSelectionOnceSized, let collectionView {
            // Stays at the top if the selection is in view there.
            let cell = photos().selectedIndexPath.flatMap(collectionView.layoutAttributesForItem(at:))
            if let cell, let scrollView, Self.uncoveredRect(of: scrollView).contains(cell.frame) {
                revealsSelectionOnceSized = false
            } else {
                revealSelection()
            }
        }
    }

    /// macOS has made room for the bars, and has scrolled for that as far as it wanted.
    func scrollViewDidMakeRoom() {
        attemptPendingScrollRestore()
    }

    /// Shows the active photo after Loupe view, if it isn't in view. That can only
    /// be told once macOS has said how much the toolbars cover.
    func scrollViewDidTile() {
        guard showsActiveItemOnceCovered, let scrollView, let collectionView, scrollView.window != nil,
              // Nothing covers the filmstrip.
              layout == .filmstrip || scrollView.contentInsets.bottom > 0 else {
            return
        }
        showsActiveItemOnceCovered = false
        if let cell = photos().selectedIndexPath.flatMap(collectionView.layoutAttributesForItem(at:)),
           !Self.uncoveredRect(of: scrollView).contains(cell.frame) {
            // On the way, a scroll bar can appear. Nobody has seen the photos at the noted
            // place yet, so that doesn't count as scrolling there.
            let wasApplying = isApplyingScrollRestore
            isApplyingScrollRestore = true
            revealSelection()
            isApplyingScrollRestore = wasApplying
            noteScrollAnchor(isScrolled: true)
        }
        seeNewPhotos(isScrolled: true)
    }

    /// The part of the content that is in view and not under a bar.
    ///
    /// The grid scrolls under its own toolbar, the messages and the filter row, not under
    /// the window's toolbar. macOS says how
    /// much is covered in `contentInsets`, and lets the content scroll that much further.
    static func uncoveredRect(of scrollView: NSScrollView) -> NSRect {
        let bounds = scrollView.contentView.bounds
        let insets = scrollView.contentInsets
        return NSRect(
            x: bounds.minX + insets.left,
            y: bounds.minY + insets.top,
            width: max(0, bounds.width - insets.left - insets.right),
            height: max(0, bounds.height - insets.top - insets.bottom)
        )
    }

    /// Returns the first item that nothing covers and its offset from the
    /// uncovered part, which is stable across window resizes and item
    /// insertions.
    ///
    /// - Parameter covered: How much the bars covered when the user scrolled here, if that
    ///   counts and not what they cover now.
    func currentScrollAnchor(below covered: Double? = nil) -> (index: Int, anchor: BrowserScrollAnchor)? {
        guard let scrollView, let collectionView else {
            return nil
        }
        let photos = photos()
        let itemIDs = photos.itemIDs
        // Asks the layout, because right after `reloadData` there are no cells.
        var uncovered = Self.uncoveredRect(of: scrollView)
        if let covered {
            let end = uncovered.maxY
            uncovered.origin.y += covered - coveredAtTop
            uncovered.size.height = max(0, end - uncovered.minY)
        }
        let cells = (collectionView.collectionViewLayout?.layoutAttributesForElements(in: uncovered) ?? [])
            .compactMap { cell in cell.indexPath.map { (index: $0.item, frame: cell.frame) } }
            .filter { $0.index < itemIDs.count && $0.frame.intersects(uncovered) }
            .sorted { $0.index < $1.index }
        // Of a row that is mostly covered, the user rather sees the next one.
        guard let first = cells.first(where: {
            uncovered.contains(NSPoint(x: $0.frame.midX, y: $0.frame.midY))
        }) ?? cells.first else {
            return nil
        }
        let itemID = itemIDs[first.index]
        let itemKey = photos.loadedItems?[itemID]?.path.canonicalKey
        let anchor = BrowserScrollAnchor(
            itemID: itemID,
            itemCanonicalKey: itemKey,
            offsetX: Double(first.frame.minX - uncovered.minX),
            offsetY: Double(first.frame.minY - uncovered.minY)
        )
        return anchor.isValid ? (first.index, anchor) : nil
    }

    /// Applies the pending one-shot scroll restore once the grid has
    /// non-zero geometry and layout attributes. Returns false to retry on
    /// a later frame or bounds change; the token is consumed only after a
    /// successful scroll.
    private func attemptPendingScrollRestore() {
        guard hasPendingScrollRestore, let restore = scrollRestore else {
            return
        }
        guard let scrollView, let collectionView,
              collectionView.frame.width > 0,
              collectionView.frame.height > 0,
              scrollView.contentView.bounds.width > 0,
              scrollView.contentView.bounds.height > 0,
              // A new view gets the room for the bars only in its first layout, and macOS
              // scrolls it then. `scrollViewDidMakeRoom` comes after that.
              scrollView.contentInsets.top >= scrollView.additionalSafeAreaInsets.top,
              scrollView.contentInsets.bottom >= scrollView.additionalSafeAreaInsets.bottom else {
            return
        }
        let place = PlaceAfterChange.place(
            returningTo: restore.anchor.itemID, because: restore.cause, in: placeNow)
        if layout == .grid {
            // The bars from before are none of the business of a new view.
            model.barsAtGridAnchor = barsAtPlace
        }
        if case let .noted(index) = place {
            guard scroll(to: inPlace(restore.anchor), ofItem: index, in: collectionView, scrollView) else {
                return
            }
            anchoredWidth = rowWidth
        }
        lastScrollRestoreToken = restore.token
        consumeRestoreInModel(token: restore.token)
        if case .noted = place {
            if restore.cause.showsActivePhoto {
                showsActiveItemOnceCovered = true
                scrollViewDidTile()
            }
            seeNewPhotos(isScrolled: true)
        } else {
            go(to: place)
        }
    }

    /// Puts an item where the anchor has it, or as near as the content allows.
    /// Returns whether the scroll landed there.
    private func scroll(
        to anchor: BrowserScrollAnchor, ofItem index: Int,
        in collectionView: NSCollectionView, _ scrollView: NSScrollView
    ) -> Bool {
        collectionView.layoutSubtreeIfNeeded()
        let indexPath = IndexPath(item: index, section: 0)
        guard let attributes = collectionView.layoutAttributesForItem(at: indexPath) else {
            return false
        }
        let clip = scrollView.contentView
        var origin = Self.clampedScrollOrigin(
            anchor: anchor,
            itemFrame: attributes.frame,
            clipSize: clip.bounds.size,
            documentSize: Self.contentSize(of: collectionView),
            insets: scrollView.contentInsets,
            gridLimits: gridLimits
        )
        origin.y = Self.wholePixel(origin.y, in: scrollView)
        isApplyingScrollRestore = true
        Self.growToContent(collectionView, in: clip)
        clip.scroll(to: origin)
        scrollView.reflectScrolledClipView(clip)
        isApplyingScrollRestore = false
        // The clip view can clamp against a document view whose frame has
        // not caught up with the collection layout yet. A restore only consumes
        // its token once the scroll actually landed; otherwise it retries when
        // the frame or bounds change again.
        return abs(clip.bounds.origin.x - origin.x) < 0.5
            && abs(clip.bounds.origin.y - origin.y) < 0.5
    }

    /// macOS would scroll to a whole pixel itself, but only in its next layout, and then it looks
    /// as if the user had scrolled. Down, so that a photo that is exactly half in view stays that.
    private static func wholePixel(_ position: CGFloat, in scrollView: NSScrollView) -> CGFloat {
        guard let scale = scrollView.window?.backingScaleFactor else { return position }
        return (position * scale).rounded(.down) / scale
    }

    private static func contentSize(of collectionView: NSCollectionView) -> CGSize {
        let size = collectionView.collectionViewLayout?.collectionViewContentSize ?? .zero
        return size.width > 0 && size.height > 0 ? size : collectionView.frame.size
    }

    /// Pure clamping used by scroll restore and its unit tests.
    static func clampedScrollOrigin(
        anchor: BrowserScrollAnchor,
        itemFrame: CGRect,
        clipSize: CGSize,
        documentSize: CGSize,
        insets: NSEdgeInsets = NSEdgeInsets(),
        gridLimits: ScrollLimits? = nil
    ) -> CGPoint {
        clampedScrollOrigin(
            CGPoint(
                x: itemFrame.minX - CGFloat(anchor.offsetX) - insets.left,
                y: itemFrame.minY - CGFloat(anchor.offsetY) - insets.top
            ),
            clipSize: clipSize,
            documentSize: documentSize,
            insets: insets,
            gridLimits: gridLimits
        )
    }

    /// The nearest origin that `ScrollLimits` allow.
    ///
    /// - Parameter gridLimits: Set to return to where the user was, and not when they go to
    ///   another photo.
    private static func clampedScrollOrigin(
        _ origin: CGPoint, clipSize: CGSize, documentSize: CGSize, insets: NSEdgeInsets,
        gridLimits: ScrollLimits? = nil
    ) -> CGPoint {
        let width = ScrollLimits.Room(covered: insets.left, length: clipSize.width)
        let height = ScrollLimits.Room(covered: insets.top, length: clipSize.height)
        return CGPoint(
            x: ScrollLimits(
                contentLength: documentSize.width, coveredAfter: insets.right, now: width, atPlace: width
            ).nearest(to: origin.x),
            y: (gridLimits ?? ScrollLimits(
                contentLength: documentSize.height, coveredAfter: insets.bottom, now: height, atPlace: height
            )).nearest(to: origin.y)
        )
    }

    private func consumeRestoreInModel(token: Int) {
        let model = self.model
        let layout = self.layout
        Task { @MainActor in
            model.consumeScrollRestore(token: token, for: layout)
        }
    }

    /// In a view that just got its size, the collection view is still as small as
    /// its scroll view. That has nothing to scroll then, and goes back to the
    /// start as soon as macOS makes room for a toolbar.
    private static func growToContent(_ collectionView: NSCollectionView, in clip: NSClipView) {
        guard let content = collectionView.collectionViewLayout?.collectionViewContentSize else {
            return
        }
        collectionView.setFrameSize(NSSize(
            width: max(content.width, clip.bounds.width),
            height: max(content.height, clip.bounds.height)
        ))
    }

    /// Centers the selected item in the part that nothing covers.
    private func revealSelection() {
        guard let scrollView, let collectionView else {
            return
        }
        let clip = scrollView.contentView
        let size = clip.bounds.size
        revealsSelectionOnceSized = size.width <= 0 || size.height <= 0
        guard !revealsSelectionOnceSized, let selectedIndexPath = photos().selectedIndexPath,
              let layout = collectionView.collectionViewLayout,
              let cell = layout.layoutAttributesForItem(at: selectedIndexPath)?.frame else {
            return
        }
        Self.growToContent(collectionView, in: clip)
        let uncovered = Self.uncoveredRect(of: scrollView)
        var origin = clip.bounds.origin
        if self.layout == .filmstrip {
            origin.x += cell.midX - uncovered.midX
        } else {
            // If it doesn't fit, its upper edge is what counts. In a low window, that is so
            // until the filmstrip has given way to a new message.
            origin.y += min(cell.midY - uncovered.midY, cell.minY - uncovered.minY)
        }
        origin = Self.clampedScrollOrigin(
            origin,
            clipSize: size,
            documentSize: collectionView.frame.size,
            insets: scrollView.contentInsets
        )
        clip.scroll(to: NSPoint(
            x: Self.wholePixel(origin.x, in: scrollView), y: Self.wholePixel(origin.y, in: scrollView)))
        scrollView.reflectScrolledClipView(clip)
    }

    /// Scrolls the grid by what the bars leave of it, less one row, so that a row that was cut
    /// off is whole then. Does nothing in the filmstrip.
    ///
    /// At once and not in an animation, which a held key would start again and again. For
    /// AppKit it is the user's scrolling like any other: that notes the place and counts the
    /// new photos above.
    func scrollByPage(down: Bool) {
        guard let scrollView, let grid = collectionView?.collectionViewLayout as? ThumbnailGridLayout else {
            return
        }
        let height = Self.uncoveredRect(of: scrollView).height
        // Where less than two rows have room, it goes on by one, but never past a photo.
        let page = max(height - grid.rowHeight, min(height, grid.rowHeight))
        let clip = scrollView.contentView
        userDidScroll()
        clip.scroll(to: clip.constrainBoundsRect(clip.bounds.offsetBy(dx: 0, dy: down ? page : -page)).origin)
        scrollView.reflectScrolledClipView(clip)
    }
}
