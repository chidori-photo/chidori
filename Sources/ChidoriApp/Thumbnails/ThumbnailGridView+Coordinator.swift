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
        private var folderID: Int64?
        private var itemIDs: [Int64] = []
        private var itemsByID: [Int64: MediaItem] = [:]
        private var states: [Int64: ThumbnailState] = [:]
        private var selectedItemID: Int64?
        private(set) var selectedIndexPath: IndexPath?
        private var isApplyingSelection = false
        private var requestedItemIDs: Set<Int64> = []
        private var prefetchedItemIDs: [Int: Int64] = [:]
        private var thumbnailSide: Double = ThumbnailGridMetrics.filmstripSide
        private var snapshotRevision = 0
        private var unavailableItemIDs: Set<Int64> = []
        private var accessibilityLabel = ""

        init(model: AppModel, isHorizontal: Bool = false) {
            self.model = model
            self.isHorizontal = isHorizontal
            self.layout = isHorizontal ? .filmstrip : .grid
            imageCache.totalCostLimit = 64 * 1024 * 1024
        }

        init(model: AppModel, layout: ThumbnailGridViewLayout) {
            self.model = model
            self.layout = layout
            self.isHorizontal = layout == .filmstrip
            imageCache.totalCostLimit = 64 * 1024 * 1024
        }

        func update(
            folderID: Int64,
            snapshot: MediaIDSnapshot? = nil,
            snapshotRevision: Int = 0,
            items: [MediaItem],
            states: [Int64: ThumbnailState],
            unavailableItemIDs: Set<Int64> = [],
            selectedItemID: Int64?,
            thumbnailSize: Double = ThumbnailGridMetrics.defaultSide,
            accessibilityLabel: String,
            scrollRestore: BrowserScrollRestore? = nil
        ) {
            let revisionChanged = self.snapshotRevision != snapshotRevision
            let newIDs = snapshot?.itemIDs ?? items.map(\.id)
            var newItemsByID: [Int64: MediaItem] = [:]
            newItemsByID.reserveCapacity(items.count)
            for item in items {
                newItemsByID[item.id] = item
            }
            let folderChanged = self.folderID != folderID
            let countChanged = self.itemIDs.count != newIDs.count
            let selectionChanged = self.selectedItemID != selectedItemID
            let layout = isHorizontal ? ThumbnailGridViewLayout.filmstrip : .grid
            let newSide = ThumbnailGridMetrics.thumbnailSide(
                layout: layout,
                requested: thumbnailSize
            )
            let sideChanged = thumbnailSide != newSide
            thumbnailSide = newSide
            self.folderID = folderID
            self.itemIDs = newIDs
            self.itemsByID = newItemsByID
            self.states = states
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
            if folderChanged || countChanged || revisionChanged {
                if folderChanged {
                    prefetchedItemIDs.removeAll()
                    requestedItemIDs.removeAll()
                }
                collectionView.reloadData()
                resolveSelectionIndex()
                applySelection(to: collectionView, reveal: selectedIndexPath != nil)
                return
            }
            if selectionChanged {
                resolveSelectionIndex()
                applySelection(to: collectionView, reveal: selectedIndexPath != nil)
            }
            var missingIDs: [Int64] = []
            for indexPath in collectionView.indexPathsForVisibleItems() {
                guard indexPath.item < itemIDs.count,
                      let cell = collectionView.item(at: indexPath) as? ThumbnailCollectionItem else {
                    continue
                }
                let itemID = itemIDs[indexPath.item]
                if let item = itemsByID[itemID] {
                    let state = states[item.id]
                    cell.configure(
                        item: item,
                        state: state,
                        imageCache: imageCache,
                        thumbnailSide: thumbnailSide
                    )
                    if state == nil {
                        requestThumbnail(item, priority: .visible)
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
            if reveal, let selectedIndexPath {
                collectionView.scrollToItems(
                    at: [selectedIndexPath],
                    scrollPosition: isHorizontal ? .centeredHorizontally : .centeredVertically
                )
            }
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
            if let item = itemsByID[itemID] {
                cell.configure(
                    item: item,
                    state: states[item.id],
                    imageCache: imageCache,
                    thumbnailSide: thumbnailSide
                )
                if states[item.id] == nil {
                    requestThumbnail(item, priority: .visible)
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
                if let item = itemsByID[itemID] {
                    requestThumbnail(item, priority: .prefetch)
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
        /// Right-clicking selects the item so the menu and action bar agree.
        func makeContextMenu(for indexPath: IndexPath?) -> NSMenu? {
            guard let indexPath, indexPath.item < itemIDs.count else {
                return nil
            }
            let itemID = itemIDs[indexPath.item]
            let item = itemsByID[itemID]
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
        private func requestThumbnail(_ item: MediaItem, priority: ThumbnailPriority) {
            requestedItemIDs.insert(item.id)
            let model = self.model
            let ownerID = self.ownerID
            Task { @MainActor in
                model.requestThumbnail(for: item, priority: priority, owner: ownerID)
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
