// Trying photos again that couldn't be loaded: docs/design/menus.md#photos.
#if DEBUG
import AppKit
import SwiftUI
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

/// Four photos in the grid, some of which can't be loaded.
@MainActor
private struct FailedPhotos {
    let nas = UnsteadyNAS()
    let folder: LargeFolder
    let grid: SmallGrid
    var model: AppModel { folder.model }

    init(_ prepare: (UnsteadyNAS) -> Void) async throws {
        prepare(nas)
        folder = try await LargeFolder(names: ["a.jpg", "b.jpg", "c.jpg", "d.jpg"], thumbnailGenerator: nas)
        grid = SmallGrid(model: folder.model)
        await settle()
    }

    func close() {
        grid.coordinator.tearDown()
        folder.remove()
    }

    func id(_ name: String) throws -> Int64 { try #require(folder.item(named: name)).id }

    /// Until the details of all photos are read, nothing is loaded anymore, and nothing waits for a connection check.
    func settle() async {
        await waitUntil {
            grid.update()
            return model.recovery == nil && model.thumbnails.requests.running.isEmpty
                && folder.items.count == 4
                && folder.items.allSatisfy { ![nil, .loading].contains(model.thumbnails[$0.id]) }
        }
        grid.update()
    }

    func cell(_ name: String) throws -> ThumbnailCollectionItem {
        let index = try #require(folder.shownNames.firstIndex(of: name))
        return try #require(
            grid.collectionView.item(at: IndexPath(item: index, section: 0)) as? ThumbnailCollectionItem)
    }

    func select(_ names: [String]) throws {
        model.selectItem(nil)
        for name in names { model.toggleItem(try id(name)) }
        grid.update()
    }

    func menu(of name: String) throws -> NSMenu {
        model.makePhotoMenu(for: try id(name), folder.item(named: name))
    }
}

@MainActor
@Test func tryAgainReadsTheSelectedPhotosThatFailedOnce() async throws {
    let photos = try await FailedPhotos {
        $0.damage("a.jpg")
        $0.fail("b.jpg", with: .unreadable)
        $0.fail("c.jpg", with: .unreadable)
    }
    defer { photos.close() }
    try photos.select(["a.jpg", "b.jpg", "d.jpg"])
    let (items, asked) = (photos.folder.items, photos.nas.askedNames.count)
    #expect(!menuTitles(try photos.menu(of: "c.jpg")).contains { $0.hasPrefix("Try Again for") }, "only that one")
    let menu = try photos.menu(of: "a.jpg")
    #expect(menuTitles(menu).suffix(2) == ["-", "Try Again for 2 Photos"])
    #expect(grayItems(menu)["Try Again for 2 Photos"] == nil)

    photos.nas.fail("b.jpg", with: nil)
    let damaged = try photos.cell("a.jpg")
    let picture = damaged.pictureView?.image
    menu.performActionForItem(at: menu.numberOfItems - 1)
    // All that the photo shows on the way.
    var hasChanged = false
    await waitUntil {
        photos.grid.update()
        hasChanged = hasChanged || damaged.line?.stringValue != "Damaged" || damaged.isWaiting
            || damaged.pictureView?.image !== picture
        return photos.nas.askedNames.count >= asked + 2 && photos.model.thumbnails.requests.running.isEmpty
    }
    await photos.settle()
    #expect(!hasChanged)
    #expect(damaged.line?.stringValue == "Damaged")
    #expect(try photos.cell("b.jpg").line?.stringValue == "")
    #expect(try photos.cell("c.jpg").line?.stringValue == "Unreadable")
    #expect(photos.nas.askedNames.dropFirst(asked).sorted() == ["a.jpg", "b.jpg"])
    #expect(photos.folder.items == items)
    #expect(menuTitles(try photos.menu(of: "a.jpg")).last == "Try Again for 1 Photo")
    try photos.select(["b.jpg"])
    #expect(!menuTitles(try photos.menu(of: "b.jpg")).contains("Try Again"))
}

/// A photo that takes too long is tried once more by itself after a connection check, but not if the user
/// has just done that.
@MainActor
@Test func tryAgainReadsAPhotoOnceAlsoIfTheReasonIsAnotherOne() async throws {
    let photos = try await FailedPhotos { $0.fail("a.jpg", with: .unreadable) }
    defer { photos.close() }
    photos.nas.fail("a.jpg", with: .timedOut)
    try photos.select(["a.jpg"])
    let model = photos.model
    let shown = model.photosInMenu(model.selection, areSelected: true, clicked: nil)
    model.tryAgain(shown)
    #expect(model.whyTryingAgainIsOff(for: shown) == "chidori is already trying again.")
    model.tryAgain(shown)
    await photos.settle()
    #expect(try photos.cell("a.jpg").line?.stringValue == "Too slow")
    #expect(photos.nas.askedNames.count { $0 == "a.jpg" } == 2)
}

@MainActor
@Test func tryAgainIsAlsoForTheLargePhoto() throws {
    let model = PreviewFixtures.makeModel()
    let items = try #require(model.folderContents).items
    func titles(_ item: MediaItem) -> [String] {
        model.selectItem(item.id)
        model.loupe = LoupeState(failedItem: item)
        return menuTitles(model.makePhotoMenu(for: item.id, item))
    }
    let photo = try #require(items.first { $0.kind == .photo && !$0.isMissing })
    #expect(titles(photo).last == "Try Again")
    model.tryAgain(model.photosInMenu(model.selection, areSelected: true, clicked: photo))
    #expect(model.loupe?.retryCount == 1)
    // A video has no large picture, and a missing photo isn't read.
    for item in items where item.kind != .photo || item.isMissing {
        #expect(!titles(item).contains("Try Again"), "\(item.displayName)")
    }
}
#endif
