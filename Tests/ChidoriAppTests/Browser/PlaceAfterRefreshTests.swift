// Covers "New photos don't move the ones I look at" and "Only I go to another photo" in
// features/browsing/folder-refresh.feature.
#if DEBUG
import AppKit
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

/// Which photo is active.
enum ActivePhoto: CaseIterable {
    case none, inView, outOfView
}

@MainActor
private func openApp(photos: Int = 400) async throws -> HostedApp {
    let app = await HostedApp(try makeLoupeModel(NumberedPhotoLoader()))
    try await app.showNumberedPhotos(photos)
    return app
}

@MainActor
private extension HostedApp {
    func strip() throws -> NSCollectionView { try #require(filmstrip as NSCollectionView?) }

    var itemIDs: [Int64] { model.openContents?.snapshot.itemIDs ?? [] }

    /// Shows the open folder with these photos, as a refresh does that finds them.
    func refresh(_ change: (inout [Int64]) -> Void) async throws {
        let folder = try #require(model.folderContents).folder
        var itemIDs = itemIDs
        change(&itemIDs)
        model.showFolderContents(FolderContents(
            folder: folder, snapshot: try MediaIDSnapshot(folderID: folder.id, itemIDs: itemIDs), items: []))
        await settle()
    }

    func scrollStrip(to x: CGFloat) async throws {
        let area = try #require(try strip().enclosingScrollView)
        area.contentView.scroll(to: NSPoint(x: x, y: 0))
        area.reflectScrolledClipView(area.contentView)
        await settle()
    }

    func index(of itemID: Int64) throws -> Int {
        try #require(itemIDs.firstIndex(of: itemID))
    }

    /// How far below the upper edge of the grid's area a photo is.
    func height(of itemID: Int64) throws -> CGFloat {
        try gridFrame().maxY - cellFrame(ofItem: index(of: itemID)).maxY
    }

    /// How far to the right a photo in the filmstrip is.
    func stripPlace(of itemID: Int64) throws -> CGFloat {
        try cellFrame(ofItem: index(of: itemID), in: strip()).minX
    }

    /// The photo nearest to the middle of the filmstrip.
    func photoInTheMiddleOfTheStrip() throws -> Int64 {
        let strip = try strip()
        let middle = NSPoint(x: strip.visibleRect.midX, y: strip.visibleRect.midY)
        let cells = strip.collectionViewLayout?.layoutAttributesForElements(in: strip.visibleRect) ?? []
        let nearest = cells.min { abs($0.frame.midX - middle.x) < abs($1.frame.midX - middle.x) }
        return itemIDs[try #require(nearest?.indexPath).item]
    }

    func offsets() throws -> [CGPoint] {
        try [grid(), strip()].map { try #require($0.enclosingScrollView).contentView.bounds.origin }
    }
}

extension WindowTests {
    @Test(arguments: ActivePhoto.allCases, [-20, 0, 1, 3, 150])
    func aRefreshKeepsThePhotosInViewWhereTheyAre(active: ActivePhoto, added: Int) async throws {
        let app = try await openApp()
        defer { app.close() }
        if active != .none {
            app.model.selectItem(app.itemIDs[active == .inView ? 201 : 390])
            await app.settle()
        }
        // Rows and photos are cut off at the edges.
        let row = try #require(app.grid().layoutAttributesForItem(at: IndexPath(item: 201, section: 0))).frame
        try app.scrollGrid(to: row.minY - 70)
        let cell = try #require(app.strip().layoutAttributesForItem(at: IndexPath(item: 200, section: 0))).frame
        try await app.scrollStrip(to: cell.minX - 333)
        let inView = try app.photosInView().range
        let photo = app.itemIDs[active == .inView ? 201 : inView.lowerBound]
        try #require(inView.contains(try app.index(of: photo)))
        let stripPhoto = active == .inView ? photo : try app.photoInTheMiddleOfTheStrip()
        let (height, stripPlace) = (try app.height(of: photo), try app.stripPlace(of: stripPhoto))

        // Several in a row, as while the folder is being indexed.
        for round in 1...2 {
            try await app.refresh { itemIDs in
                if added < 0 {
                    itemIDs.removeFirst(-added)
                } else {
                    itemIDs.insert(contentsOf: (0..<added).map { Int64(round * 20_000 + $0) }, at: 5)
                }
            }
            #expect(abs(try app.height(of: photo) - height) < 1, "round \(round)")
            #expect(abs(try app.stripPlace(of: stripPhoto) - stripPlace) < 1, "round \(round)")
        }
    }

    /// New photos between the topmost one and mine can't leave both in place.
    @Test func myActivePhotoKeepsItsPlaceBeforeOthers() async throws {
        let app = try await openApp()
        defer { app.close() }
        await app.resize(to: NSSize(width: 960, height: 900))
        try app.scrollGrid(to: 5_000)
        await app.settle()
        let inView = try app.photosInView().range
        let photo = app.itemIDs[inView.upperBound]
        app.model.selectItem(photo)
        await app.settle()
        try app.scrollGrid(to: 5_000)
        await app.settle()
        let height = try app.height(of: photo)
        try await app.refresh { $0.insert(contentsOf: 20_000..<20_020, at: inView.lowerBound + 1) }
        #expect(abs(try app.height(of: photo) - height) < 1)
    }

    /// Another size of the filmstrip would show all of it.
    @Test func aPhotoThatIsCutOffStaysSo() async throws {
        let app = try await openApp()
        defer { app.close() }
        let photo = app.itemIDs[200]
        app.model.selectItem(photo)
        await app.settle()
        let cell = try #require(app.strip().layoutAttributesForItem(at: IndexPath(item: 200, section: 0))).frame
        try await app.scrollStrip(to: cell.minX + 30)
        let place = try app.stripPlace(of: photo)
        try await app.refresh { $0.insert(contentsOf: 20_000..<20_005, at: 0) }
        #expect(abs(try app.stripPlace(of: photo) - place) < 1)
    }

    /// The first photo in view is gone, so the next one that is left keeps its height.
    @Test func thePhotosThatAreLeftKeepTheirPlace() async throws {
        let app = try await openApp()
        defer { app.close() }
        try app.scrollGrid(to: 5_000)
        try await app.scrollStrip(to: 9_000)
        let first = try app.photosInView().range.lowerBound
        let (gone, left) = (app.itemIDs[first], app.itemIDs[first + 1])
        let middle = try app.photoInTheMiddleOfTheStrip()
        let beside = app.itemIDs[try app.index(of: middle) + 1]
        let (height, place) = (try app.height(of: left), try app.stripPlace(of: beside))
        let pitch = try app.stripPlace(of: beside) - app.stripPlace(of: middle)
        try await app.refresh { itemIDs in
            itemIDs.removeAll { $0 == gone || $0 == middle }
            itemIDs.insert(contentsOf: 20_000..<20_100, at: 0)
        }
        #expect(abs(try app.height(of: left) - height) < 1)
        // One of the two beside the one that is gone keeps its place.
        #expect(abs(try app.stripPlace(of: beside) - place) <= pitch + 1)
    }

    /// Looking for a photo any farther would keep the main thread busy.
    @Test(arguments: ActivePhoto.allCases)
    func veryManyNewPhotosAtOnceCanMoveMine(active: ActivePhoto) async throws {
        let app = try await openApp()
        defer { app.close() }
        if active != .none {
            app.model.selectItem(app.itemIDs[active == .inView ? 201 : 390])
            await app.settle()
        }
        let row = try #require(app.grid().layoutAttributesForItem(at: IndexPath(item: 201, section: 0))).frame
        try app.scrollGrid(to: row.minY - 70)
        try await app.scrollStrip(to: 200 * 92 - 333)
        let (height, offsets) = (try app.height(of: app.itemIDs[201]), try app.offsets())
        let photo = app.itemIDs[201]
        try await app.refresh { $0.insert(contentsOf: 20_000..<120_401, at: 0) }
        if active == .inView {
            #expect(abs(try app.height(of: photo) - height) < 1)
        } else {
            #expect(try app.offsets() == offsets)
        }
    }

    /// - Parameter isGone: Otherwise the item stands for another photo now.
    @Test(arguments: [true, false], [false, true])
    func anotherActivePhotoAfterARefreshDoesNotScroll(isGone: Bool, isLoupe: Bool) async throws {
        let app = try await openApp()
        defer { app.close() }
        let (active, other) = (app.itemIDs[200], app.itemIDs[20])
        app.model.selection = MediaSelection([active, other], activeID: active)
        await app.settle()
        if isLoupe {
            app.model.openLoupe()
            await app.settle()
        }
        // In the same row, before the photo that is gone.
        let left = app.itemIDs[199]
        let height = isLoupe ? 0 : try app.height(of: left)
        let place = try app.stripPlace(of: left)
        if isGone {
            try await app.refresh { $0.removeAll { $0 == active } }
        } else {
            app.model.deselectItem(active)
            await app.settle()
        }
        try #require(app.model.selectedItemID == other)
        let strip = try app.strip()
        let frame = try app.cellFrame(ofItem: app.index(of: other), in: strip)
        #expect(strip.convert(strip.visibleRect, to: nil).contains(frame) == isLoupe)
        if !isLoupe {
            #expect(abs(try app.height(of: left) - height) < 1)
            #expect(abs(try app.stripPlace(of: left) - place) <= 93)
        }

        // What the user selects is shown as always, also if it is the same photo.
        if !isLoupe {
            try #require(try !app.showsWholeCell(ofItem: 20))
            app.model.selectItem(app.itemIDs[300])
            await app.settle()
            app.model.selectItem(other)
            await app.settle()
            #expect(try app.showsWholeCell(ofItem: 20))
        }
    }
}
#endif
