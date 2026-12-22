import AppKit
import ChidoriDomain
import ChidoriServices

extension ThumbnailGridView {
    @MainActor
    final class Coordinator: NSObject, NSCollectionViewDataSource, NSCollectionViewDelegate, NSCollectionViewPrefetching {
        private let model: AppModel
        private let ownerID = UUID()
        private let isHorizontal: Bool
        let layout: ThumbnailGridViewLayout
        private let imageCache = NSCache<NSString, NSImage>()
        weak var collectionView: NSCollectionView?
        private weak var scrollView: NSScrollView?
        private var folderID: Int64?
        private var itemIDs: [Int64] = []
        private var loadedItems = LoadedMediaItems()
        /// What was in view before `reloadData`. Until the next layout, the
        /// collection view has no cells and says that nothing is visible.
        private var itemIDsBeforeReload: [Int64] = []
        private var selectedItemID: Int64?
        private(set) var selectedIndexPath: IndexPath?
        private var isApplyingSelection = false
        private var requestedItemIDs: Set<Int64> = []
        private var prefetchedItemIDs: [Int: Int64] = [:]
        private var thumbnailSide: Double = ThumbnailGridMetrics.filmstripSide
        private var snapshotRevision = 0
        /// The sort change that the displayed order includes.
        private var sortRevision = 0
        private var unavailableItemIDs: Set<Int64> = []
        private var accessibilityLabel = ""
        private var isApplyingScrollRestore = false
        private var lastScrollRestoreToken: Int?
        private var pendingScrollRestore: BrowserScrollRestore?
        /// A new view has no size yet and can't scroll to the selection.
        private var revealsSelectionOnceSized = false

        convenience init(model: AppModel, isHorizontal: Bool = false) {
            self.init(model: model, layout: isHorizontal ? .filmstrip : .grid)
        }

        init(model: AppModel, layout: ThumbnailGridViewLayout) {
            self.model = model
            self.layout = layout
            self.isHorizontal = layout == .filmstrip
            imageCache.totalCostLimit = 64 * 1024 * 1024
            super.init()
            model.visibleItemIDsByView[ownerID] = { [weak self] in
                self?.visibleItemIDs ?? []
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
            folderID: Int64,
            snapshot: MediaIDSnapshot,
            snapshotRevision: Int = 0,
            loadedItems: LoadedMediaItems,
            unavailableItemIDs: Set<Int64> = [],
            selectedItemID: Int64?,
            thumbnailSize: Double = ThumbnailGridMetrics.defaultSide,
            accessibilityLabel: String,
            scrollRestore: BrowserScrollRestore? = nil
        ) {
            let revisionChanged = self.snapshotRevision != snapshotRevision
            let folderChanged = self.folderID != folderID
            let countChanged = itemIDs.count != snapshot.count
            let reloads = folderChanged || countChanged || revisionChanged
            if reloads {
                // The visible positions still belong to the old order here.
                itemIDsBeforeReload = folderChanged ? [] : visibleItemIDs
            }
            let selectionChanged = self.selectedItemID != selectedItemID
            let layout = self.layout
            let newSide = ThumbnailGridMetrics.thumbnailSide(
                layout: layout,
                requested: thumbnailSize
            )
            let sideChanged = thumbnailSide != newSide
            thumbnailSide = newSide
            self.folderID = folderID
            self.itemIDs = snapshot.itemIDs
            self.loadedItems = loadedItems
            self.snapshotRevision = snapshotRevision
            self.unavailableItemIDs = unavailableItemIDs
            self.selectedItemID = selectedItemID
            self.accessibilityLabel = accessibilityLabel
            guard let collectionView else {
                return
            }
            if sideChanged,
               let flowLayout = collectionView.collectionViewLayout as? NSCollectionViewFlowLayout {
                let cellSize = ThumbnailGridMetrics.cellSize(
                    layout: layout,
                    requested: thumbnailSize
                )
                flowLayout.itemSize = NSSize(width: cellSize.width, height: cellSize.height)
                flowLayout.invalidateLayout()
            }
            collectionView.setAccessibilityLabel(accessibilityLabel)
            if let scrollRestore {
                if scrollRestore.token != lastScrollRestoreToken {
                    pendingScrollRestore = scrollRestore
                }
            } else {
                pendingScrollRestore = nil
                lastScrollRestoreToken = nil
            }
            let hasPendingRestore = pendingScrollRestore.map {
                $0.token != lastScrollRestoreToken
            } ?? false
            if reloads {
                if folderChanged {
                    prefetchedItemIDs.removeAll()
                    requestedItemIDs.removeAll()
                }
                let sortChanged = sortRevision != model.sortRevision
                sortRevision = model.sortRevision
                // `reloadData` forgets the collection view's selection, so it
                // is always set again. Scrolling to it is only right after the
                // user did something: a refresh must not undo their scrolling.
                collectionView.reloadData()
                resolveSelectionIndex()
                applySelection(
                    to: collectionView,
                    reveal: !hasPendingRestore && selectedIndexPath != nil
                        && (folderChanged || selectionChanged || sortChanged)
                )
                attemptPendingScrollRestore()
                return
            }
            if selectionChanged {
                resolveSelectionIndex()
                applySelection(
                    to: collectionView,
                    reveal: !hasPendingRestore && selectedIndexPath != nil
                )
            }
            attemptPendingScrollRestore()
            var missingIDs: [Int64] = []
            for indexPath in collectionView.indexPathsForVisibleItems() {
                guard indexPath.item < itemIDs.count,
                      let cell = collectionView.item(at: indexPath) as? ThumbnailCollectionItem else {
                    continue
                }
                let itemID = itemIDs[indexPath.item]
                if let item = loadedItems[itemID] {
                    let state = model.thumbnailStates[itemID]
                    cell.configure(
                        item: item,
                        state: state,
                        imageCache: imageCache,
                        thumbnailSide: thumbnailSide
                    )
                    if state == nil {
                        requestThumbnail(for: itemID, priority: .visible)
                    } else if state == .unavailable {
                        cancelThumbnail(for: item.id, priority: .visible)
                    }
                } else if unavailableItemIDs.contains(itemID) {
                    cell.configureUnavailable(itemID: itemID, thumbnailSide: thumbnailSide)
                } else {
                    cell.configurePlaceholder(itemID: itemID, thumbnailSide: thumbnailSide)
                    missingIDs.append(itemID)
                }
            }
            if !missingIDs.isEmpty {
                requestItems(for: missingIDs)
            }
        }

        /// Starts observing bounds and frame changes so user scrolling reports
        /// the visible anchor and scroll restores retry once geometry exists.
        func observeScroll(in scrollView: NSScrollView) {
            self.scrollView = scrollView
            scrollView.contentView.postsBoundsChangedNotifications = true
            scrollView.postsFrameChangedNotifications = true
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(clipViewBoundsDidChange(_:)),
                name: NSView.boundsDidChangeNotification,
                object: scrollView.contentView
            )
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(scrollViewFrameDidChange(_:)),
                name: NSView.frameDidChangeNotification,
                object: scrollView
            )
        }

        @objc private func clipViewBoundsDidChange(_ notification: Notification) {
            if pendingScrollRestore.map({ $0.token != lastScrollRestoreToken }) ?? false {
                attemptPendingScrollRestore()
                return
            }
            guard !isApplyingScrollRestore,
                  !itemIDs.isEmpty,
                  let anchor = currentScrollAnchor() else {
                return
            }
            model.recordScrollAnchor(anchor, for: layout)
        }

        @objc private func scrollViewFrameDidChange(_ notification: Notification) {
            attemptPendingScrollRestore()
            if revealsSelectionOnceSized, let collectionView {
                // Stays at the top if the selection is in view there.
                let cell = selectedIndexPath.flatMap(collectionView.layoutAttributesForItem(at:))
                if let cell, let scrollView, Self.uncoveredRect(of: scrollView).contains(cell.frame) {
                    revealsSelectionOnceSized = false
                } else {
                    revealSelection(in: collectionView)
                }
            }
        }

        /// The part of the content that is in view and not under a toolbar.
        ///
        /// The grid also scrolls under the toolbars. macOS says how much they
        /// cover in `contentInsets`, and lets the content scroll that much further.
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

        /// Returns the first visible item and its offset from the uncovered part,
        /// which is stable across window resizes and item insertions, and while
        /// messages come and go above the grid.
        private func currentScrollAnchor() -> BrowserScrollAnchor? {
            guard let collectionView,
                  let scrollView = collectionView.enclosingScrollView ?? self.scrollView,
                  let first = collectionView.indexPathsForVisibleItems().min(),
                  first.item < itemIDs.count,
                  let attributes = collectionView.layoutAttributesForItem(at: first) else {
                return nil
            }
            let origin = Self.uncoveredRect(of: scrollView).origin
            let itemID = itemIDs[first.item]
            let itemKey = loadedItems[itemID]?.path.canonicalKey
            let anchor = BrowserScrollAnchor(
                itemID: itemID,
                itemCanonicalKey: itemKey,
                offsetX: Double(attributes.frame.minX - origin.x),
                offsetY: Double(attributes.frame.minY - origin.y)
            )
            return anchor.isValid ? anchor : nil
        }

        /// Applies the pending one-shot scroll restore once the grid has
        /// non-zero geometry and layout attributes. Returns false to retry on
        /// a later frame or bounds change; the token is consumed only after a
        /// successful scroll.
        private func attemptPendingScrollRestore() {
            guard let restore = pendingScrollRestore,
                  restore.token != lastScrollRestoreToken else {
                return
            }
            guard let collectionView,
                  let scrollView = collectionView.enclosingScrollView ?? self.scrollView,
                  collectionView.frame.width > 0,
                  collectionView.frame.height > 0,
                  scrollView.contentView.bounds.width > 0,
                  scrollView.contentView.bounds.height > 0 else {
                return
            }
            guard let index = itemIDs.firstIndex(of: restore.anchor.itemID) else {
                // The anchor vanished from the snapshot; consume silently.
                lastScrollRestoreToken = restore.token
                pendingScrollRestore = nil
                consumeRestoreInModel(token: restore.token)
                return
            }
            collectionView.layoutSubtreeIfNeeded()
            let indexPath = IndexPath(item: index, section: 0)
            guard let attributes = collectionView.layoutAttributesForItem(at: indexPath) else {
                return
            }
            let clip = scrollView.contentView
            let layoutContentSize = collectionView.collectionViewLayout?.collectionViewContentSize
                ?? .zero
            let documentSize: CGSize
            if layoutContentSize.width > 0, layoutContentSize.height > 0 {
                documentSize = layoutContentSize
            } else {
                documentSize = collectionView.frame.size
            }
            let origin = Self.clampedScrollOrigin(
                anchor: restore.anchor,
                itemFrame: attributes.frame,
                clipSize: clip.bounds.size,
                documentSize: documentSize,
                insets: scrollView.contentInsets
            )
            isApplyingScrollRestore = true
            Self.growToContent(collectionView, in: clip)
            clip.scroll(to: origin)
            scrollView.reflectScrolledClipView(clip)
            isApplyingScrollRestore = false
            // The clip view can clamp against a document view whose frame has
            // not caught up with the collection layout yet. Only consume the
            // token once the scroll actually landed; otherwise retry when the
            // frame or bounds change again.
            guard abs(clip.bounds.origin.x - origin.x) < 0.5,
                  abs(clip.bounds.origin.y - origin.y) < 0.5 else {
                return
            }
            lastScrollRestoreToken = restore.token
            pendingScrollRestore = nil
            consumeRestoreInModel(token: restore.token)
        }

        /// Pure clamping used by scroll restore and its unit tests.
        static func clampedScrollOrigin(
            anchor: BrowserScrollAnchor,
            itemFrame: CGRect,
            clipSize: CGSize,
            documentSize: CGSize,
            insets: NSEdgeInsets = NSEdgeInsets()
        ) -> CGPoint {
            clampedScrollOrigin(
                CGPoint(
                    x: itemFrame.minX - CGFloat(anchor.offsetX) - insets.left,
                    y: itemFrame.minY - CGFloat(anchor.offsetY) - insets.top
                ),
                clipSize: clipSize,
                documentSize: documentSize,
                insets: insets
            )
        }

        /// The nearest origin that shows no space beyond the content, except
        /// under the toolbars.
        private static func clampedScrollOrigin(
            _ origin: CGPoint, clipSize: CGSize, documentSize: CGSize, insets: NSEdgeInsets
        ) -> CGPoint {
            let maxX = max(-insets.left, documentSize.width - clipSize.width + insets.right)
            let maxY = max(-insets.top, documentSize.height - clipSize.height + insets.bottom)
            return CGPoint(
                x: min(max(origin.x, -insets.left), maxX),
                y: min(max(origin.y, -insets.top), maxY)
            )
        }

        private func consumeRestoreInModel(token: Int) {
            let model = self.model
            let layout = self.layout
            Task { @MainActor in
                model.consumeScrollRestore(token: token, for: layout)
            }
        }

        private func resolveSelectionIndex() {
            if let selectedItemID,
               let itemIndex = itemIDs.firstIndex(of: selectedItemID) {
                selectedIndexPath = IndexPath(item: itemIndex, section: 0)
                return
            }
            selectedIndexPath = nil
            if selectedItemID != nil {
                let model = self.model
                Task { @MainActor in
                    model.selectItem(nil)
                }
            }
        }

        private func applySelection(to collectionView: NSCollectionView, reveal: Bool) {
            let target: Set<IndexPath> = selectedIndexPath.map { [$0] } ?? []
            guard collectionView.selectionIndexPaths != target else {
                return
            }
            isApplyingSelection = true
            collectionView.selectionIndexPaths = target
            isApplyingSelection = false
            if reveal {
                revealSelection(in: collectionView)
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

        /// Centers the selected item in the part that no toolbar covers.
        private func revealSelection(in collectionView: NSCollectionView) {
            guard let scrollView = collectionView.enclosingScrollView else {
                return
            }
            let clip = scrollView.contentView
            let size = clip.bounds.size
            revealsSelectionOnceSized = size.width <= 0 || size.height <= 0
            guard !revealsSelectionOnceSized, let selectedIndexPath,
                  let layout = collectionView.collectionViewLayout,
                  let cell = layout.layoutAttributesForItem(at: selectedIndexPath)?.frame else {
                return
            }
            Self.growToContent(collectionView, in: clip)
            let uncovered = Self.uncoveredRect(of: scrollView)
            var origin = clip.bounds.origin
            if isHorizontal {
                origin.x += cell.midX - uncovered.midX
            } else {
                origin.y += cell.midY - uncovered.midY
            }
            clip.scroll(to: Self.clampedScrollOrigin(
                origin,
                clipSize: size,
                documentSize: collectionView.frame.size,
                insets: scrollView.contentInsets
            ))
            scrollView.reflectScrolledClipView(clip)
        }

        func collectionView(
            _ collectionView: NSCollectionView,
            didSelectItemsAt indexPaths: Set<IndexPath>
        ) {
            guard !isApplyingSelection else {
                return
            }
            guard let indexPath = indexPaths.first,
                  indexPath.item < itemIDs.count else {
                return
            }
            let itemID = itemIDs[indexPath.item]
            let model = self.model
            Task { @MainActor in
                model.selectItem(itemID)
            }
        }

        func collectionView(
            _ collectionView: NSCollectionView,
            didDeselectItemsAt indexPaths: Set<IndexPath>
        ) {
            guard !isApplyingSelection, collectionView.selectionIndexPaths.isEmpty else {
                return
            }
            let model = self.model
            Task { @MainActor in
                model.selectItem(nil)
            }
        }

        func tearDown() {
            NotificationCenter.default.removeObserver(self)
            let ids = requestedItemIDs
            let model = self.model
            let ownerID = self.ownerID
            if !ids.isEmpty {
                Task { @MainActor in
                    for itemID in ids {
                        model.cancelThumbnailRequest(
                            for: itemID,
                            priority: .visible,
                            owner: ownerID
                        )
                    }
                }
            }
            model.visibleItemIDsByView.removeValue(forKey: ownerID)
            requestedItemIDs.removeAll()
            prefetchedItemIDs.removeAll()
            imageCache.removeAllObjects()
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
            if let item = loadedItems[itemID] {
                model.noteItemShown(itemID)
                let state = model.thumbnailStates[itemID]
                cell.configure(
                    item: item,
                    state: state,
                    imageCache: imageCache,
                    thumbnailSide: thumbnailSide
                )
                if state == nil {
                    requestThumbnail(for: itemID, priority: .visible)
                }
                if loadedItems.needsReading(itemID) {
                    requestItems(for: [itemID])
                }
            } else if unavailableItemIDs.contains(itemID) {
                cell.configureUnavailable(itemID: itemID, thumbnailSide: thumbnailSide)
            } else {
                cell.configurePlaceholder(itemID: itemID, thumbnailSide: thumbnailSide)
                requestItems(for: [itemID])
            }
            return cell
        }

        func collectionView(
            _ collectionView: NSCollectionView,
            didEndDisplaying item: NSCollectionViewItem,
            forRepresentedObjectAt indexPath: IndexPath
        ) {
            guard let cell = item as? ThumbnailCollectionItem,
                  let itemID = cell.representedItemID else {
                return
            }
            cancelThumbnail(for: itemID, priority: .visible)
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
                    requestThumbnail(for: itemID, priority: .prefetch)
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
                cancelThumbnail(for: itemID, priority: .prefetch)
            }
        }

        /// Builds the item context menu for the row or cell under the pointer.
        /// Right-clicking selects the item, so the toolbar is about the same one.
        func makeContextMenu(for indexPath: IndexPath?) -> NSMenu? {
            guard let indexPath, indexPath.item < itemIDs.count else {
                return nil
            }
            let itemID = itemIDs[indexPath.item]
            let item = loadedItems[itemID]
            model.selectItem(itemID)
            let menu = NSMenu()
            menu.autoenablesItems = false
            let quickLook = NSMenuItem(
                title: "Quick Look",
                action: #selector(quickLookFromMenu(_:)),
                keyEquivalent: ""
            )
            quickLook.target = self
            quickLook.representedObject = NSNumber(value: itemID)
            quickLook.isEnabled = !model.isPerformingMediaItemAction
                && item.map { !$0.isMissing && ($0.kind == .photo || $0.kind == .video) } == true
            menu.addItem(quickLook)

            let reveal = NSMenuItem(
                title: "Reveal in Finder",
                action: #selector(revealFromMenu(_:)),
                keyEquivalent: ""
            )
            reveal.target = self
            reveal.representedObject = NSNumber(value: itemID)
            reveal.isEnabled = !model.isPerformingMediaItemAction
                && item.map { !$0.isMissing } == true
            menu.addItem(reveal)

            let openVideo = NSMenuItem(
                title: "Open in External Player",
                action: #selector(openVideoFromMenu(_:)),
                keyEquivalent: ""
            )
            openVideo.target = self
            openVideo.representedObject = NSNumber(value: itemID)
            openVideo.isEnabled = !model.isPerformingMediaItemAction
                && item.map { !$0.isMissing && $0.kind == .video } == true
            menu.addItem(openVideo)
            return menu
        }

        @objc private func quickLookFromMenu(_ sender: NSMenuItem) {
            performMenuAction(.quickLook, sender: sender)
        }

        @objc private func revealFromMenu(_ sender: NSMenuItem) {
            performMenuAction(.revealInFinder, sender: sender)
        }

        @objc private func openVideoFromMenu(_ sender: NSMenuItem) {
            performMenuAction(.openVideoExternally, sender: sender)
        }

        private func performMenuAction(
            _ action: MediaItemBrowserAction,
            sender: NSMenuItem
        ) {
            guard let itemID = (sender.representedObject as? NSNumber)?.int64Value else {
                return
            }
            let model = self.model
            Task { @MainActor in
                await model.performMediaItemAction(action, forItemID: itemID)
            }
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

        /// The collection view may call these from inside a SwiftUI update or
        /// layout pass; hop to the next main-actor turn before mutating
        /// observable model state to avoid modifying state during view update.
        private func requestThumbnail(for itemID: Int64, priority: ThumbnailPriority) {
            requestedItemIDs.insert(itemID)
            let model = self.model
            let ownerID = self.ownerID
            Task { @MainActor in
                model.requestThumbnail(forItemID: itemID, priority: priority, owner: ownerID)
            }
        }

        private func cancelThumbnail(for itemID: Int64, priority: ThumbnailPriority) {
            if priority == .visible {
                requestedItemIDs.remove(itemID)
            }
            let model = self.model
            let ownerID = self.ownerID
            Task { @MainActor in
                model.cancelThumbnailRequest(
                    for: itemID,
                    priority: priority,
                    owner: ownerID
                )
            }
        }
    }
}
