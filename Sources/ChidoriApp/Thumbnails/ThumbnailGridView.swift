import AppKit
import SwiftUI
import ChidoriDomain
import ChidoriServices

/// Orientation for the recycled AppKit thumbnail collection view.
enum ThumbnailGridViewLayout: Hashable, Sendable {
    case grid
    case filmstrip
}

/// Recycled AppKit collection-view grid or filmstrip for the media items of a view.
///
/// Cells request visible thumbnails through the model, while the prefetch
/// data source requests a band ahead with lower priority and cancels work for
/// cells that never appear. Cells are recycled by `NSCollectionView`, so the
/// grid only creates views for the visible window. Grid and filmstrip share
/// `AppModel.selection`.
struct ThumbnailGridView: NSViewRepresentable {
    let model: AppModel
    let source: PhotoSource
    let snapshot: MediaIDSnapshot
    let snapshotRevision: Int
    let loadedItems: LoadedMediaItems
    /// SwiftUI calls `updateNSView` if a property of this struct changed. The
    /// items and thumbnails change inside shared objects, which look the same as
    /// before, so these numbers stand for them.
    private let itemChangeCount: Int
    private let thumbnailChangeCount: Int
    /// Those that belong to the other properties. When SwiftUI calls `updateNSView`, the model can have newer
    /// ones already, whose photos and selection only come with the next update.
    private let placeChanges: PlaceChanges
    /// Tells whose change of `selection` the window shows (`SeenSelection`).
    private let selectionRevision: Int
    let unavailableItemIDs: Set<Int64>
    let selection: MediaSelection
    let layout: ThumbnailGridViewLayout
    let thumbnailSize: Double
    let accessibilityLabel: String
    let scrollRestore: BrowserScrollRestore?
    /// How much the window's toolbar covers at the upper edge. Photos move with it, unlike with
    /// what follows below it.
    let windowToolbar: Double
    /// How much the messages and the filter row cover below that.
    let coveredAtTop: Double
    /// How much taller the grid is, because the filmstrip gave way to them.
    let gainedAtBottom: Double
    /// How much the grid's toolbar covers at the lower edge.
    let coveredAtBottom: Double

    init(
        model: AppModel,
        source: PhotoSource,
        snapshot: MediaIDSnapshot,
        snapshotRevision: Int = 0,
        loadedItems: LoadedMediaItems,
        unavailableItemIDs: Set<Int64> = [],
        accessibilityLabel: String,
        selection: MediaSelection = MediaSelection(),
        layout: ThumbnailGridViewLayout = .grid,
        thumbnailSize: Double = ThumbnailGridMetrics.defaultSide,
        scrollRestore: BrowserScrollRestore? = nil,
        windowToolbar: Double = 0,
        coveredAtTop: Double = 0,
        gainedAtBottom: Double = 0,
        coveredAtBottom: Double = 0
    ) {
        self.model = model
        self.source = source
        self.snapshot = snapshot
        self.snapshotRevision = snapshotRevision
        self.loadedItems = loadedItems
        itemChangeCount = loadedItems.changeCount
        thumbnailChangeCount = model.thumbnails.changeCount
        placeChanges = model.placeChanges
        selectionRevision = model.selectionRevision
        self.unavailableItemIDs = unavailableItemIDs
        self.selection = selection
        self.layout = layout
        self.thumbnailSize = thumbnailSize
        self.accessibilityLabel = accessibilityLabel
        self.scrollRestore = scrollRestore
        self.windowToolbar = windowToolbar
        self.coveredAtTop = coveredAtTop
        self.gainedAtBottom = gainedAtBottom
        self.coveredAtBottom = coveredAtBottom
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(model: model, layout: layout)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let collectionLayout: NSCollectionViewLayout
        switch layout {
        case .grid:
            let gridLayout = ThumbnailGridLayout()
            gridLayout.requestedSide = ThumbnailGridMetrics.clampedSide(thumbnailSize)
            gridLayout.onRowWidth = { [weak coordinator = context.coordinator] width in
                coordinator?.noteRowWidth(width)
            }
            collectionLayout = gridLayout
        case .filmstrip:
            collectionLayout = FilmstripLayout(side: ThumbnailGridMetrics.clampedFilmstripSide(thumbnailSize))
        }

        let collectionView = ThumbnailCollectionView()
        collectionView.collectionViewLayout = collectionLayout
        // Without this it wouldn't take the keyboard focus. The coordinator does the
        // selecting.
        collectionView.isSelectable = true
        collectionView.backgroundColors = [.clear]
        collectionView.register(
            ThumbnailCollectionItem.self,
            forItemWithIdentifier: ThumbnailCollectionItem.identifier
        )
        collectionView.dataSource = context.coordinator
        collectionView.delegate = context.coordinator
        collectionView.prefetchDataSource = context.coordinator
        collectionView.setAccessibilityLabel(accessibilityLabel)

        let scrollView = ThumbnailScrollView()
        scrollView.onTile = { [weak coordinator = context.coordinator] in
            coordinator?.place.scrollViewDidTile()
        }
        scrollView.onLayout = { [weak coordinator = context.coordinator] in
            coordinator?.place.scrollViewDidLayOut()
        }
        scrollView.hasVerticalScroller = layout == .grid
        scrollView.hasHorizontalScroller = layout == .filmstrip
        scrollView.autohidesScrollers = true
        scrollView.contentView = ThumbnailClipView()
        scrollView.drawsBackground = false
        scrollView.documentView = collectionView
        scrollView.automaticallyAdjustsContentInsets = false
        // `updateNSView`, which follows, adds what changes at the upper edge.
        scrollView.contentInsets.bottom = coveredAtBottom
        context.coordinator.collectionView = collectionView
        if layout == .grid {
            model.seenPhotos.selection.noteComing(of: ObjectIdentifier(context.coordinator))
        }
        context.coordinator.place.observeScroll(in: scrollView)
        collectionView.coordinator = context.coordinator
        context.coordinator.update(
            source: source,
            snapshot: snapshot,
            snapshotRevision: snapshotRevision,
            loadedItems: loadedItems,
            unavailableItemIDs: unavailableItemIDs,
            selection: selection,
            thumbnailSize: thumbnailSize,
            accessibilityLabel: accessibilityLabel,
            scrollRestore: scrollRestore,
            placeChanges: placeChanges
        )
        context.coordinator.showed(selection, revision: selectionRevision)
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        // SwiftUI calls this function again when something changes that it read from the model, here
        // the names of the labels.
        context.coordinator.labels = model.labelText
        context.coordinator.place.cover(coveredAtTop, below: windowToolbar, gainedAtBottom: gainedAtBottom)
        context.coordinator.update(
            source: source,
            snapshot: snapshot,
            snapshotRevision: snapshotRevision,
            loadedItems: loadedItems,
            unavailableItemIDs: unavailableItemIDs,
            selection: selection,
            thumbnailSize: thumbnailSize,
            accessibilityLabel: accessibilityLabel,
            scrollRestore: scrollRestore,
            placeChanges: placeChanges
        )
        context.coordinator.showed(selection, revision: selectionRevision)
    }

    static func dismantleNSView(_ nsView: NSScrollView, coordinator: Coordinator) {
        coordinator.tearDown()
        // SwiftUI may take it out of the window only later. Until then, it would be found
        // instead of the view in its place, and get the keyboard (`LibraryPanelsView.photos`).
        nsView.removeFromSuperview()
    }
}

#if DEBUG
#Preview("Thumbnail grid") {
    PreviewFixtures.thumbnailGridPreview(layout: .grid)
}

#Preview("Grid loading and unavailable cells") {
    PreviewFixtures.thumbnailGridPreview(layout: .grid, mixedStates: true)
}

#Preview("Filmstrip") {
    PreviewFixtures.thumbnailGridPreview(layout: .filmstrip)
}
#endif
