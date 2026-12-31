import AppKit
import Foundation
import SwiftUI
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
    let origin = PlaceKeeper.clampedScrollOrigin(
        anchor: anchor,
        itemFrame: CGRect(x: 40, y: 200, width: 100, height: 100),
        clipSize: CGSize(width: 300, height: 200),
        documentSize: CGSize(width: 1_000, height: 1_200)
    )
    #expect(origin == CGPoint(x: 30, y: 175))

    let low = PlaceKeeper.clampedScrollOrigin(
        anchor: anchor,
        itemFrame: CGRect(x: 0, y: 0, width: 100, height: 100),
        clipSize: CGSize(width: 300, height: 200),
        documentSize: CGSize(width: 1_000, height: 1_200)
    )
    #expect(low == CGPoint(x: 0, y: 0))

    let high = PlaceKeeper.clampedScrollOrigin(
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
    coordinator.place.observeScroll(in: scrollView)

    let anchor = BrowserScrollAnchor(
        itemID: items[10].id,
        itemCanonicalKey: items[10].path.canonicalKey,
        offsetX: 0,
        offsetY: 10
    )
    let restore = BrowserScrollRestore(anchor: anchor, token: 1)
    coordinator.update(
        source: .folder(1),
        snapshot: snapshot,
        snapshotRevision: 1,
        loadedItems: LoadedMediaItems(items),
        selection: MediaSelection(),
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
        source: .folder(1),
        snapshot: snapshot,
        snapshotRevision: 1,
        loadedItems: LoadedMediaItems(items),
        selection: MediaSelection(),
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

/// At launch, messages can come before the grid has its first layout, in which it goes to the
/// saved place.
@MainActor
@Test func theSavedPlaceIsBelowAMessageThatComesBeforeTheFirstLayout() throws {
    let model = AppModel(openEnvironment: { throw AppStartupError.unexpected })
    let items = try (1...60).map { try scrollTestItem(id: Int64($0)) }
    let anchor = BrowserScrollAnchor(itemID: 31, itemCanonicalKey: nil, offsetX: 0, offsetY: 10)
    model.browserScrollAnchors[.grid] = anchor
    func grid(coveredAtTop: Double) throws -> ThumbnailGridView {
        ThumbnailGridView(
            model: model, source: .folder(1), snapshot: try MediaIDSnapshot(folderID: 1, itemIDs: items.map(\.id)),
            loadedItems: LoadedMediaItems(items), accessibilityLabel: "Items",
            scrollRestore: BrowserScrollRestore(anchor: anchor, token: 1),
            coveredAtTop: coveredAtTop, coveredAtBottom: 44)
    }
    let host = NSHostingView(rootView: try grid(coveredAtTop: 0))
    let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 400, height: 400), styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    defer { window.close() }
    window.contentView = host
    host.rootView = try grid(coveredAtTop: 38)
    window.layoutIfNeeded()
    func find(_ view: NSView) -> ThumbnailScrollView? {
        view as? ThumbnailScrollView ?? view.subviews.lazy.compactMap(find).first
    }
    let scrollView = try #require(find(host))
    let collectionView = try #require(scrollView.documentView as? NSCollectionView)
    let cell = try #require(collectionView.layoutAttributesForItem(at: IndexPath(item: 30, section: 0)))
    #expect(cell.frame.minY - PlaceKeeper.uncoveredRect(of: scrollView).minY == 10)
}

/// On a busy Mac, the active photo can go while SwiftUI is about to show what was there before. The grid
/// then learns of it with the next update, and still has to know that the user didn't choose it.
@MainActor
@Test(arguments: [ActivePhotoCause.app, .user])
func theGridGoesToAnotherActivePhotoOnlyIfIChoseIt(cause: ActivePhotoCause) throws {
    let model = AppModel(openEnvironment: { throw AppStartupError.unexpected })
    let items = try (1...400).map { try scrollTestItem(id: Int64($0)) }
    func grid(active: Int64, name: String) throws -> ThumbnailGridView {
        ThumbnailGridView(
            model: model, source: .folder(1), snapshot: try MediaIDSnapshot(folderID: 1, itemIDs: items.map(\.id)),
            loadedItems: LoadedMediaItems(items), accessibilityLabel: name,
            selection: MediaSelection([active], activeID: active))
    }
    let host = NSHostingView(rootView: try grid(active: 1, name: "Items"))
    let window = PretendWindow(
        contentRect: NSRect(x: 0, y: 0, width: 400, height: 400), styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    defer { window.close() }
    window.contentView = host
    window.layoutIfNeeded()
    func find(_ view: NSView) -> ThumbnailScrollView? {
        view as? ThumbnailScrollView ?? view.subviews.lazy.compactMap(find).first
    }
    let clipView = try #require(find(host)).contentView
    let before = clipView.bounds.minY

    // An update that still has the photo from before, for another reason.
    host.rootView = try grid(active: 1, name: "Items in Trip")
    model.placeChanges.noteActivePhoto(by: cause)
    window.layoutIfNeeded()
    host.rootView = try grid(active: 400, name: "Items in Trip")
    window.layoutIfNeeded()
    #expect((clipView.bounds.minY == before) == (cause == .app))
}

/// The same if AppKit has given the grid its size already, but hasn't laid it out yet.
@MainActor
@Test func aPlaceThatIsStillToBeShownIsNotLostWhenAMessageComes() throws {
    let model = AppModel(openEnvironment: { throw AppStartupError.unexpected })
    let coordinator = ThumbnailGridView.Coordinator(model: model, layout: .grid)
    defer { coordinator.tearDown() }
    let items = try (1...60).map { try scrollTestItem(id: Int64($0)) }
    let snapshot = try MediaIDSnapshot(folderID: 1, itemIDs: items.map(\.id))
    let scrollView = ThumbnailScrollView(frame: .zero)
    scrollView.contentView = ThumbnailClipView()
    let collectionView = ThumbnailCollectionView(frame: .zero)
    collectionView.collectionViewLayout = ThumbnailGridLayout()
    collectionView.register(
        ThumbnailCollectionItem.self,
        forItemWithIdentifier: ThumbnailCollectionItem.identifier
    )
    collectionView.dataSource = coordinator
    collectionView.delegate = coordinator
    scrollView.documentView = collectionView
    scrollView.automaticallyAdjustsContentInsets = false
    scrollView.contentInsets.bottom = 44
    let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 400, height: 400), styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    defer { window.close() }
    window.contentView?.addSubview(scrollView)
    coordinator.collectionView = collectionView
    coordinator.place.observeScroll(in: scrollView)
    let anchor = BrowserScrollAnchor(itemID: 31, itemCanonicalKey: nil, offsetX: 0, offsetY: 10)
    model.browserScrollAnchors[.grid] = anchor
    func update() {
        coordinator.update(
            source: .folder(1), snapshot: snapshot, snapshotRevision: 1, loadedItems: LoadedMediaItems(items),
            selection: MediaSelection(), accessibilityLabel: "Items",
            scrollRestore: BrowserScrollRestore(anchor: anchor, token: 1))
    }
    update()
    scrollView.frame = NSRect(x: 0, y: 0, width: 400, height: 400)
    coordinator.place.cover(38)
    scrollView.layoutSubtreeIfNeeded()
    update()
    let cell = try #require(collectionView.layoutAttributesForItem(at: IndexPath(item: 30, section: 0)))
    #expect(cell.frame.minY - PlaceKeeper.uncoveredRect(of: scrollView).minY == 10)
}

/// While the sidebar comes, AppKit makes the grid narrower for a moment than it is in the end.
@MainActor
@Test func theGridCanLookForAPhotoInTheRowsOfAnotherWidth() throws {
    final class Photos: NSObject, NSCollectionViewDataSource {
        func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int { 60 }
        func collectionView(
            _ collectionView: NSCollectionView, itemForRepresentedObjectAt indexPath: IndexPath
        ) -> NSCollectionViewItem { NSCollectionViewItem() }
    }
    let photos = Photos()
    let layout = ThumbnailGridLayout()
    let collectionView = NSCollectionView(frame: NSRect(x: 0, y: 0, width: 600, height: 400))
    collectionView.collectionViewLayout = layout
    collectionView.dataSource = photos
    func place(in width: CGFloat) -> NSRect? {
        collectionView.setFrameSize(NSSize(width: width, height: 400))
        collectionView.layoutSubtreeIfNeeded()
        return collectionView.layoutAttributesForItem(at: IndexPath(item: 30, section: 0))?.frame
    }
    let narrow = try #require(place(in: 600))
    let wide = try #require(place(in: 1_200))
    try #require(narrow.minY > wide.minY)
    _ = place(in: 600)

    var held: [NSRect] = []
    layout.hold(width: 1_200) {
        for width in [CGFloat(600), 700] {
            if let place = place(in: width) { held.append(place) }
        }
    }
    #expect(held == [wide, wide])
    #expect(place(in: 600) == narrow, "its own width counts again")
}

/// macOS puts the content on whole pixels, which can be a little farther out than the space
/// that a message of 37.5 points left.
@Test func aRoundedPlaceIsStillInTheSpaceThatAMessageLeft() {
    let now = ScrollLimits.Room(covered: 0, length: 400)
    let limits = ScrollLimits(
        contentLength: 1_000, coveredAfter: 44, now: now, atPlace: ScrollLimits.Room(covered: 37.5, length: 400))
    #expect(limits.nearest(to: -38) == -38)
    #expect(limits.nearest(to: -39) == 0)
    #expect(limits.wasAllowed(at: -38))
}

/// While macOS lets the photos bounce, they are a little beyond the space that a bar has left.
/// They return to its edge and not to where they would be without it.
@Test func beyondTheSpaceThatABarLeftIsItsEdge() {
    let now = ScrollLimits.Room(covered: 0, length: 400)
    let atStart = ScrollLimits(
        contentLength: 1_000, coveredAfter: 44, now: now, atPlace: ScrollLimits.Room(covered: 122, length: 400))
    #expect(atStart.nearest(to: -150, from: -150) == -122)
    #expect(atStart.nearest(to: -100, from: -150) == -100)
    #expect(atStart.room(at: -150).covered == 122)
    let atEnd = ScrollLimits(
        contentLength: 1_000, coveredAfter: 44, now: now, atPlace: ScrollLimits.Room(covered: 0, length: 300))
    #expect(atEnd.nearest(to: 800, from: 800) == 744)
    #expect(atEnd.nearest(to: 700, from: 800) == 700)
    #expect(atEnd.room(at: 800).length == 300)
    // Without such a space, it is the start or the end.
    let normal = ScrollLimits(contentLength: 1_000, coveredAfter: 44, now: now, atPlace: now)
    #expect(normal.nearest(to: -30, from: -30) == 0)
    #expect(normal.nearest(to: 700, from: 700) == 644)
    #expect(normal.room(at: -30).covered == 0)
    #expect(normal.room(at: 700).length == 400)
}
