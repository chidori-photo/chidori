// Scenarios: features/browsing/folder-refresh.feature, here with a list of its own instead of the
// app's window. In the window they are tried in PlaceAfterRefreshTests.
import AppKit
import Testing
@testable import ChidoriApp

/// A list of photos that nobody sees, in a grid 400 points wide and high.
@MainActor
private final class PlainGrid: NSObject, NSCollectionViewDataSource {
    let model = AppModel(openEnvironment: { throw AppStartupError.unexpected })
    let keeper: PlaceKeeper
    private let scrollView = ThumbnailScrollView(frame: NSRect(x: 0, y: 0, width: 400, height: 400))
    private let list = NSCollectionView()
    private(set) var itemIDs: [Int64]

    init(_ itemIDs: [Int64]) {
        self.itemIDs = itemIDs
        keeper = PlaceKeeper(model: model, layout: .grid)
        super.init()
        scrollView.contentView = ThumbnailClipView()
        list.collectionViewLayout = ThumbnailGridLayout()
        list.dataSource = self
        scrollView.documentView = list
        keeper.photos = { [weak self] in PlaceKeeper.Photos(itemIDs: self?.itemIDs ?? []) }
        keeper.observeScroll(in: scrollView)
        list.setFrameSize(NSSize(width: 400, height: 400))
        list.layoutSubtreeIfNeeded()
        list.setFrameSize(list.collectionViewLayout?.collectionViewContentSize ?? .zero)
    }

    /// Scrolls as the user does.
    func scroll(to y: CGFloat) {
        scrollView.contentView.scroll(to: NSPoint(x: 0, y: y))
    }

    /// Shows other photos, as the coordinator does after a refresh.
    func refresh(_ newIDs: [Int64]) {
        let change = PlaceChange(photos: .refresh)
        let before = keeper.before(change)
        itemIDs = newIDs
        list.reloadData()
        keeper.goOn(after: change, from: before)
    }

    /// How far a photo is from the upper edge.
    func distance(of itemID: Int64) throws -> CGFloat {
        let index = try #require(itemIDs.firstIndex(of: itemID))
        let cell = try #require(list.layoutAttributesForItem(at: IndexPath(item: index, section: 0)))
        return cell.frame.minY - scrollView.contentView.bounds.minY
    }

    var notedID: Int64? { model.browserScrollAnchors[.grid]?.itemID }

    func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int {
        itemIDs.count
    }

    func collectionView(
        _ collectionView: NSCollectionView, itemForRepresentedObjectAt indexPath: IndexPath
    ) -> NSCollectionViewItem {
        let item = NSCollectionViewItem()
        item.view = NSView()
        return item
    }
}

@MainActor
@Test func thePhotosStayWhereTheUserScrolledWhenOthersComeAbove() throws {
    let grid = PlainGrid(Array(101...200))
    defer { grid.keeper.stop() }
    grid.scroll(to: 1_000)
    let noted = try #require(grid.notedID)
    try #require(noted > 101, "the user scrolled away from the start")
    let distance = try grid.distance(of: noted)

    grid.refresh(Array(1...200))

    #expect(abs(try grid.distance(of: noted) - distance) < 0.5)
    #expect(grid.notedID == noted)
}

@MainActor
@Test func afterStopNothingIsNotedAnymore() throws {
    let grid = PlainGrid(Array(1...100))
    grid.scroll(to: 1_000)
    let noted = try #require(grid.notedID)
    grid.keeper.stop()
    grid.scroll(to: 0)
    #expect(grid.notedID == noted)
}

@MainActor
@Test func scrollingGoesOnForAMomentAfterEachStep() {
    let grid = PlainGrid([1])
    defer { grid.keeper.stop() }
    let start = ContinuousClock.now
    var now = start
    grid.keeper.now = { now }
    #expect(!grid.keeper.isScrolling)
    grid.keeper.userDidScroll()
    now = start + .milliseconds(150)
    #expect(grid.keeper.isScrolling)
    grid.keeper.userDidScroll()
    now = start + .milliseconds(300)
    #expect(grid.keeper.isScrolling)
    now = start + .milliseconds(400)
    #expect(!grid.keeper.isScrolling)
}
