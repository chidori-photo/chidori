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
}

#if DEBUG
#Preview("Thumbnail grid") {
    let contents = PreviewFixtures.folderContents()!
    let model = PreviewFixtures.makeModel()
    ThumbnailGridView(
        model: model,
        folderID: contents.folder.id,
        snapshot: contents.snapshot,
        snapshotRevision: 1,
        items: contents.items,
        states: PreviewFixtures.thumbnailStates(for: contents.items),
        accessibilityLabel: "Items in Photos",
        selectedItemID: contents.items.first?.id,
        layout: .grid,
        thumbnailSize: 160
    )
    .frame(width: 760, height: 460)
}

#Preview("Filmstrip") {
    let contents = PreviewFixtures.folderContents()!
    let model = PreviewFixtures.makeModel()
    ThumbnailGridView(
        model: model,
        folderID: contents.folder.id,
        snapshot: contents.snapshot,
        snapshotRevision: 1,
        items: contents.items,
        states: PreviewFixtures.thumbnailStates(for: contents.items),
        accessibilityLabel: "Filmstrip",
        selectedItemID: contents.items.first?.id,
        layout: .filmstrip
    )
    .frame(width: 760, height: 198)
}
#endif
