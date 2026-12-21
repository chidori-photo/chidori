import AppKit
import SwiftUI
import ChidoriDomain
import ChidoriServices

/// Orientation for the recycled AppKit thumbnail collection view.
enum ThumbnailGridViewLayout {
    case grid
    case filmstrip
}

/// Recycled AppKit collection-view grid or filmstrip for a folder's media items.
///
/// Cells request visible thumbnails through the model, while the prefetch
/// data source requests a band ahead with lower priority and cancels work for
/// cells that never appear. Cells are recycled by `NSCollectionView`, so the
/// grid only creates views for the visible window. Grid and filmstrip selection
/// mirrors `AppModel.selectedItemID`.
struct ThumbnailGridView: NSViewRepresentable {
    let model: AppModel
    let folderID: Int64
    let snapshot: MediaIDSnapshot?
    let snapshotRevision: Int
    let items: [MediaItem]
    let states: [Int64: ThumbnailState]
    let unavailableItemIDs: Set<Int64>
    let selectedItemID: Int64?
    let layout: ThumbnailGridViewLayout
    let thumbnailSize: Double
    let accessibilityLabel: String

    init(
        model: AppModel,
        folderID: Int64,
        snapshot: MediaIDSnapshot? = nil,
        snapshotRevision: Int = 0,
        items: [MediaItem],
        states: [Int64: ThumbnailState],
        unavailableItemIDs: Set<Int64> = [],
        accessibilityLabel: String,
        selectedItemID: Int64? = nil,
        layout: ThumbnailGridViewLayout = .grid,
        thumbnailSize: Double = ThumbnailGridMetrics.defaultSide
    ) {
        self.model = model
        self.folderID = folderID
        self.snapshot = snapshot
        self.snapshotRevision = snapshotRevision
        self.items = items
        self.states = states
        self.unavailableItemIDs = unavailableItemIDs
        self.selectedItemID = selectedItemID
        self.layout = layout
        self.thumbnailSize = thumbnailSize
        self.accessibilityLabel = accessibilityLabel
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(model: model, isHorizontal: layout == .filmstrip)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let flowLayout = NSCollectionViewFlowLayout()
        let initialCellSize = ThumbnailGridMetrics.cellSize(
            layout: layout,
            requested: thumbnailSize
        )
        flowLayout.itemSize = NSSize(
            width: initialCellSize.width,
            height: initialCellSize.height
        )
        flowLayout.minimumInteritemSpacing = 12
        flowLayout.minimumLineSpacing = 12
        flowLayout.sectionInset = NSEdgeInsets(top: 16, left: 16, bottom: 16, right: 16)
        if layout == .filmstrip {
            flowLayout.scrollDirection = .horizontal
            // Keep the 190 pt cell fully inside the 198 pt filmstrip band.
            flowLayout.sectionInset = NSEdgeInsets(top: 4, left: 16, bottom: 4, right: 16)
        }

        let collectionView = NSCollectionView()
        collectionView.collectionViewLayout = flowLayout
        collectionView.isSelectable = true
        collectionView.allowsMultipleSelection = false
        collectionView.backgroundColors = [.clear]
        collectionView.register(
            ThumbnailCollectionItem.self,
            forItemWithIdentifier: ThumbnailCollectionItem.identifier
        )
        collectionView.dataSource = context.coordinator
        collectionView.delegate = context.coordinator
        collectionView.prefetchDataSource = context.coordinator
        collectionView.setAccessibilityLabel(accessibilityLabel)

        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = layout == .grid
        scrollView.hasHorizontalScroller = layout == .filmstrip
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        scrollView.documentView = collectionView
        context.coordinator.collectionView = collectionView
        context.coordinator.update(
            folderID: folderID,
            snapshot: snapshot,
            snapshotRevision: snapshotRevision,
            items: items,
            states: states,
            unavailableItemIDs: unavailableItemIDs,
            selectedItemID: selectedItemID,
            thumbnailSize: thumbnailSize,
            accessibilityLabel: accessibilityLabel
        )
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        context.coordinator.update(
            folderID: folderID,
            snapshot: snapshot,
            snapshotRevision: snapshotRevision,
            items: items,
            states: states,
            unavailableItemIDs: unavailableItemIDs,
            selectedItemID: selectedItemID,
            thumbnailSize: thumbnailSize,
            accessibilityLabel: accessibilityLabel
        )
    }

    static func dismantleNSView(_ nsView: NSScrollView, coordinator: Coordinator) {
        coordinator.tearDown()
    }

    @MainActor
    final class Coordinator: NSObject, NSCollectionViewDataSource, NSCollectionViewDelegate, NSCollectionViewPrefetching {
        private let model: AppModel
        private let ownerID = UUID()
        private let isHorizontal: Bool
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
            accessibilityLabel: String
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

/// Recycled grid cell showing one media item's thumbnail or generic tile.
final class ThumbnailCollectionItem: NSCollectionViewItem {
    static let identifier = NSUserInterfaceItemIdentifier("ThumbnailCollectionItem")

    private let thumbnailView = NSImageView()
    private let nameLabel = NSTextField(labelWithString: "")
    private let stateLabel = NSTextField(labelWithString: "")
    private var configuredItem: MediaItem?
    private var configuredState: ThumbnailState?
    private var configuredSide: Double?
    private var thumbnailWidthConstraint: NSLayoutConstraint?
    private var thumbnailHeightConstraint: NSLayoutConstraint?
    private var configuredPlaceholderID: Int64?
    private var configuredUnavailableID: Int64?
    private(set) var representedItemID: Int64?

    override var isSelected: Bool {
        didSet {
            updateSelectionAppearance()
        }
    }

    private func updateSelectionAppearance() {
        thumbnailView.layer?.borderWidth = isSelected ? 2 : 0
        thumbnailView.layer?.borderColor = isSelected ? NSColor.controlAccentColor.cgColor : nil
        view.setAccessibilitySelected(isSelected)
    }

    override func loadView() {
        let root = NSView()
        thumbnailView.imageScaling = .scaleProportionallyUpOrDown
        thumbnailView.translatesAutoresizingMaskIntoConstraints = false
        thumbnailView.wantsLayer = true
        thumbnailView.layer?.cornerRadius = 6
        thumbnailView.layer?.masksToBounds = true
        thumbnailView.layer?.backgroundColor = NSColor.quaternaryLabelColor.cgColor
        thumbnailView.setAccessibilityElement(false)

        nameLabel.translatesAutoresizingMaskIntoConstraints = false
        nameLabel.lineBreakMode = .byTruncatingMiddle
        nameLabel.alignment = .center
        nameLabel.setAccessibilityElement(false)

        stateLabel.translatesAutoresizingMaskIntoConstraints = false
        stateLabel.font = NSFont.preferredFont(forTextStyle: .caption1)
        stateLabel.textColor = .secondaryLabelColor
        stateLabel.alignment = .center
        stateLabel.setAccessibilityElement(false)

        root.addSubview(thumbnailView)
        root.addSubview(nameLabel)
        root.addSubview(stateLabel)
        let widthConstraint = thumbnailView.widthAnchor.constraint(
            equalToConstant: ThumbnailGridMetrics.filmstripSide
        )
        let heightConstraint = thumbnailView.heightAnchor.constraint(
            equalToConstant: ThumbnailGridMetrics.filmstripSide
        )
        thumbnailWidthConstraint = widthConstraint
        thumbnailHeightConstraint = heightConstraint
        NSLayoutConstraint.activate([
            thumbnailView.topAnchor.constraint(equalTo: root.topAnchor, constant: 4),
            thumbnailView.centerXAnchor.constraint(equalTo: root.centerXAnchor),
            widthConstraint,
            heightConstraint,
            nameLabel.topAnchor.constraint(equalTo: thumbnailView.bottomAnchor, constant: 6),
            nameLabel.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 4),
            nameLabel.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -4),
            stateLabel.topAnchor.constraint(equalTo: nameLabel.bottomAnchor, constant: 2),
            stateLabel.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 4),
            stateLabel.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -4),
        ])
        self.view = root
    }

    /// Cache key includes content identity so a rescan that changes bytes for
    /// the same catalog item ID cannot serve a stale decoded image.
    nonisolated static func imageCacheKey(item: MediaItem, data: Data) -> NSString {
        "\(item.id)|\(item.modifiedAt)|\(item.fileSize)|\(item.path.canonicalKey)|\(data.count)|\(data.hashValue)" as NSString
    }

    /// Shows a lightweight placeholder until the visible snapshot item's
    /// metadata page arrives, while still tracking its ID for cancellation.
    func configurePlaceholder(
        itemID: Int64,
        thumbnailSide: Double = ThumbnailGridMetrics.filmstripSide
    ) {
        if configuredPlaceholderID == itemID,
           configuredItem == nil,
           configuredSide == thumbnailSide {
            return
        }
        configuredPlaceholderID = itemID
        configuredUnavailableID = nil
        configuredItem = nil
        configuredState = nil
        configuredSide = thumbnailSide
        thumbnailWidthConstraint?.constant = CGFloat(thumbnailSide)
        thumbnailHeightConstraint?.constant = CGFloat(thumbnailSide)
        representedItemID = itemID
        thumbnailView.image = placeholderImage(symbol: "photo")
        nameLabel.stringValue = "Loading…"
        stateLabel.stringValue = ""
        view.setAccessibilityElement(true)
        view.setAccessibilityRole(.group)
        updateSelectionAppearance()
        view.setAccessibilityLabel("Loading media item")
    }

    /// Shows a terminal unavailable tile when metadata cannot be loaded for a
    /// snapshot ID (catalog read failure or a vanished row).
    func configureUnavailable(
        itemID: Int64,
        thumbnailSide: Double = ThumbnailGridMetrics.filmstripSide
    ) {
        if configuredUnavailableID == itemID,
           configuredItem == nil,
           configuredSide == thumbnailSide {
            return
        }
        configuredUnavailableID = itemID
        configuredPlaceholderID = nil
        configuredItem = nil
        configuredState = nil
        configuredSide = thumbnailSide
        thumbnailWidthConstraint?.constant = CGFloat(thumbnailSide)
        thumbnailHeightConstraint?.constant = CGFloat(thumbnailSide)
        representedItemID = itemID
        thumbnailView.image = placeholderImage(symbol: "exclamationmark.triangle")
        nameLabel.stringValue = "Unavailable"
        stateLabel.stringValue = ""
        view.setAccessibilityElement(true)
        view.setAccessibilityRole(.group)
        updateSelectionAppearance()
        view.setAccessibilityLabel("Unavailable media item")
    }

    func configure(
        item: MediaItem,
        state: ThumbnailState?,
        imageCache: NSCache<NSString, NSImage>? = nil,
        thumbnailSide: Double = ThumbnailGridMetrics.filmstripSide
    ) {
        if configuredItem == item,
           configuredState == state,
           configuredPlaceholderID == nil,
           configuredUnavailableID == nil,
           configuredSide == thumbnailSide {
            return
        }
        configuredItem = item
        configuredState = state
        configuredPlaceholderID = nil
        configuredUnavailableID = nil
        configuredSide = thumbnailSide
        thumbnailWidthConstraint?.constant = CGFloat(thumbnailSide)
        thumbnailHeightConstraint?.constant = CGFloat(thumbnailSide)
        representedItemID = item.id
        nameLabel.stringValue = item.displayName
        let kindText: String
        switch item.kind {
        case .photo:
            kindText = "Photo"
        case .video:
            kindText = "Video"
        case .unsupported:
            kindText = "Unsupported"
        }
        view.setAccessibilityElement(true)
        view.setAccessibilityRole(.group)
        updateSelectionAppearance()

        if item.isMissing {
            thumbnailView.image = placeholderImage(symbol: "exclamationmark.triangle")
            stateLabel.stringValue = "Missing"
            view.setAccessibilityLabel("\(item.displayName), Missing")
            return
        }
        switch item.kind {
        case .unsupported:
            thumbnailView.image = placeholderImage(symbol: "doc")
            stateLabel.stringValue = "Unsupported"
            view.setAccessibilityLabel("\(item.displayName), Unsupported")
        case .photo, .video:
            switch state {
            case .loaded(let data):
                let cacheKey = Self.imageCacheKey(item: item, data: data)
                if let cached = imageCache?.object(forKey: cacheKey) {
                    thumbnailView.image = cached
                    stateLabel.stringValue = ""
                } else if let image = NSImage(data: data) {
                    imageCache?.setObject(image, forKey: cacheKey, cost: data.count)
                    thumbnailView.image = image
                    stateLabel.stringValue = ""
                } else {
                    thumbnailView.image = placeholderImage(symbol: "photo")
                    stateLabel.stringValue = "Unavailable"
                }
            case .unavailable:
                thumbnailView.image = placeholderImage(symbol: "photo")
                stateLabel.stringValue = "Unavailable"
            case .loading, .none:
                thumbnailView.image = placeholderImage(symbol: "photo")
                stateLabel.stringValue = state == .loading ? "Loading" : ""
            }
            let detail = stateLabel.stringValue
            view.setAccessibilityLabel(
                detail.isEmpty ? "\(item.displayName), \(kindText)" : "\(item.displayName), \(kindText), \(detail)"
            )
        }
    }

    private func placeholderImage(symbol: String) -> NSImage? {
        let image = NSImage(
            systemSymbolName: symbol,
            accessibilityDescription: nil
        )
        image?.isTemplate = true
        return image
    }
}
