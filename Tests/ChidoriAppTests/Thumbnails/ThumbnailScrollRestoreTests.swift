import AppKit
import Foundation
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

private func scrollTestItem(id: Int64) throws -> MediaItem {
    try MediaItem(
        id: id,
        volumeID: 1,
        folderID: 1,
        kind: .photo,
        path: try RelativePath("Library/\(id).jpg"),
        randomKey: try #require(RandomKey(id)),
        metadata: .photo(try PhotoMetadata(captureDate: 1)),
        fileSize: 100,
        modifiedAt: 1_000,
        dateAdded: 1_000,
        contentFingerprint: nil
    )
}

@MainActor
@Test func scrollRestoreOriginAppliesOffsetAndClampsToBounds() {
    let anchor = BrowserScrollAnchor(
        itemID: 1,
        itemCanonicalKey: "library/1.jpg",
        offsetX: 10,
        offsetY: 25
    )
    let origin = ThumbnailGridView.Coordinator.clampedScrollOrigin(
        anchor: anchor,
        itemFrame: CGRect(x: 40, y: 200, width: 100, height: 100),
        clipSize: CGSize(width: 300, height: 200),
        documentSize: CGSize(width: 1_000, height: 1_200)
    )
    #expect(origin == CGPoint(x: 30, y: 175))

    let low = ThumbnailGridView.Coordinator.clampedScrollOrigin(
        anchor: anchor,
        itemFrame: CGRect(x: 0, y: 0, width: 100, height: 100),
        clipSize: CGSize(width: 300, height: 200),
        documentSize: CGSize(width: 1_000, height: 1_200)
    )
    #expect(low == CGPoint(x: 0, y: 0))

    let high = ThumbnailGridView.Coordinator.clampedScrollOrigin(
        anchor: anchor,
        itemFrame: CGRect(x: 950, y: 1_150, width: 100, height: 100),
        clipSize: CGSize(width: 300, height: 200),
        documentSize: CGSize(width: 1_000, height: 1_200)
    )
    #expect(high == CGPoint(x: 700, y: 1_000))
}

@MainActor
@Test func coordinatorRetriesScrollRestoreOnceGeometryExists() throws {
    let model = AppModel(openEnvironment: { throw AppStartupError.unexpected })
    let coordinator = ThumbnailGridView.Coordinator(model: model, layout: .grid)
    let items = try (1...20).map { try scrollTestItem(id: Int64($0)) }
    let snapshot = try MediaIDSnapshot(folderID: 1, itemIDs: items.map(\.id))
    let scrollView = NSScrollView(frame: .zero)
    let flowLayout = NSCollectionViewFlowLayout()
    flowLayout.itemSize = NSSize(width: 80, height: 100)
    flowLayout.minimumInteritemSpacing = 12
    flowLayout.minimumLineSpacing = 12
    let collectionView = ThumbnailCollectionView(frame: .zero)
    collectionView.collectionViewLayout = flowLayout
    collectionView.register(
        ThumbnailCollectionItem.self,
        forItemWithIdentifier: ThumbnailCollectionItem.identifier
    )
    collectionView.dataSource = coordinator
    collectionView.delegate = coordinator
    scrollView.documentView = collectionView
    coordinator.collectionView = collectionView
    coordinator.observeScroll(in: scrollView)

    let anchor = BrowserScrollAnchor(
        itemID: items[10].id,
        itemCanonicalKey: items[10].path.canonicalKey,
        offsetX: 0,
        offsetY: 10
    )
    let restore = BrowserScrollRestore(anchor: anchor, token: 1)
    coordinator.update(
        folderID: 1,
        snapshot: snapshot,
        snapshotRevision: 1,
        loadedItems: LoadedMediaItems(items),
        selectedItemID: nil,
        accessibilityLabel: "Items",
        scrollRestore: restore
    )
    #expect(scrollView.contentView.bounds.origin == .zero)

    scrollView.frame = NSRect(x: 0, y: 0, width: 300, height: 200)
    collectionView.collectionViewLayout?.invalidateLayout()
    collectionView.layoutSubtreeIfNeeded()
    let contentSize = try #require(collectionView.collectionViewLayout?.collectionViewContentSize)
    collectionView.frame = NSRect(x: 0, y: 0, width: 300, height: contentSize.height)
    coordinator.update(
        folderID: 1,
        snapshot: snapshot,
        snapshotRevision: 1,
        loadedItems: LoadedMediaItems(items),
        selectedItemID: nil,
        accessibilityLabel: "Items",
        scrollRestore: restore
    )
    let attributes = try #require(
        collectionView.layoutAttributesForItem(at: IndexPath(item: 10, section: 0))
    )
    let expected = max(0, attributes.frame.minY - 10)
    #expect(abs(scrollView.contentView.bounds.origin.y - expected) < 0.5)
    coordinator.tearDown()
}
