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
        /// What the model doesn't know yet to be shown (`showed`).
        private var shownAfterLayout: (selection: MediaSelection, revision: Int)?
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

        /// - Parameter placeChanges: Those that belong to these photos and this selection, or nil if nothing
        ///   can have changed in the model since.
        func update(
            source: PhotoSource,
            snapshot: MediaIDSnapshot,
            snapshotRevision: Int = 0,
            loadedItems: LoadedMediaItems,
            unavailableItemIDs: Set<Int64> = [],
            selection: MediaSelection,
            thumbnailSize: Double = ThumbnailGridMetrics.defaultSide,
            accessibilityLabel: String,
            scrollRestore: BrowserScrollRestore? = nil,
            placeChanges: PlaceChanges? = nil
        ) {
            let placeChanges = placeChanges ?? model.placeChanges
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
                photos: !reloads ? nil : sourceChanged ? .newView : placeChanges.photosCause(since: seenChanges),
                isAnotherSize: sideChanged,
                activePhoto: activeItemChanged ? placeChanges.activePhotoCause(since: seenChanges) : nil)
            seenChanges = placeChanges.count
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
                cell.configure(
                    item: item, state: state, failure: model.thumbnails.failures[itemID], labels: labels,
                    layout: layout, fadesIn: fadesIn)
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

        /// Shows what a click or key has just selected in this view.
        private func showNewSelection() {
            show(model.selection)
            showed(model.selection, revision: model.selectionRevision)
        }

        /// Tells the model what looks selected now, or once the cells are there: after `reloadData`, there are
        /// none until the next layout.
        func showed(_ selection: MediaSelection, revision: Int) {
            guard layout == .grid else {
                return
            }
            shownAfterLayout = (selection, revision)
            if collectionView?.needsLayout == false {
                didLayOut()
            }
        }

        /// The cells show the photos and what is selected of them.
        func didLayOut() {
            if let (selection, revision) = shownAfterLayout {
                shownAfterLayout = nil
                model.windowShows(selection, revision: revision, in: self)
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
            } else if model.loupe == nil {
                model.chooseItem(itemID)
            } else {
                // What I do in Loupe view goes to all selected photos, so this is the quick way back to one.
                // The arrow keys go from one selected photo to the next.
                model.selectItem(itemID)
            }
            showNewSelection()
        }

        /// The view is in the window now.
        func photosCame() {
            model.panels?.photosCame()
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
            showNewSelection()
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
            showNewSelection()
        }

        /// Returns whether something was selected.
        @discardableResult
        func clearSelection() -> Bool {
            guard !model.selection.isEmpty else {
                return false
            }
            model.selectItem(nil)
            showNewSelection()
            return true
        }

        func tearDown() {
            NotificationCenter.default.removeObserver(self)
            isTornDown = true
            waiting.stop()
            place.stop()
            model.photosGo(from: self)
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
                model.chooseItem(itemID)
                showNewSelection()
            }
            return model.makePhotoMenu(for: itemID, loadedItems[itemID]) { [weak self] in
                self?.select($0)
            }
        }

        private func select(_ itemID: Int64) {
            model.selectItem(itemID)
            showNewSelection()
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
            guard let collectionView, let scrollView = collectionView.enclosingScrollView, let selectedIndexPath,
                  let cell = collectionView.layoutAttributesForItem(at: selectedIndexPath)?.frame else {
                return nil
            }
            collectionView.scrollToVisible(cell)
            // Otherwise the cell isn't there yet, and AppKit finds no photo at its place.
            collectionView.layoutSubtreeIfNeeded()
            return cell.intersection(PlaceKeeper.uncoveredRect(of: scrollView))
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
