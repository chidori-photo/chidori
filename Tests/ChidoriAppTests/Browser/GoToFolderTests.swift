// Scenarios: features/browsing/media-item-actions.feature
#if DEBUG
import AppKit
import SwiftUI
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

private enum MenuOfPhoto: CaseIterable {
    case context, loupe, menuBar
}

@MainActor
private extension HostedApp {
    /// The menu of the active photo.
    func menu(_ kind: MenuOfPhoto) async throws -> NSMenu {
        switch kind {
        case .context:
            let id = try #require(model.selectedItemID)
            let index = try #require(model.openContents?.snapshot.itemIDs.firstIndex(of: id))
            let cell = try cellFrame(ofItem: index)
            return try #require(try menu(onRightClickAt: NSPoint(x: cell.midX, y: cell.midY)))
        case .loupe:
            model.openLoupe()
            await settle()
            let photo = try #require(largePhoto)
            let frame = photo.convert(photo.bounds, to: nil)
            return try #require(try menu(onRightClickAt: NSPoint(x: frame.midX, y: frame.midY)))
        case .menuBar:
            let menu = NSHostingMenu(rootView: PhotoMenuItems(model: model))
            menu.update()
            return menu
        }
    }
}

@MainActor
private func openTripWithSubfolders() async throws -> (ShuffledBrowser, HostedApp) {
    let browser = try await ShuffledBrowser(order: .filename, showsSubfolders: true)
    return (browser, await HostedApp(browser.model, size: NSSize(width: 1_200, height: 850)))
}

extension WindowTests {
    @Test(arguments: MenuOfPhoto.allCases)
    fileprivate func goToFolderShowsThePhotoInItsFolder(kind: MenuOfPhoto) async throws {
        let (browser, app) = try await openTripWithSubfolders()
        defer { browser.remove(); app.close() }
        let model = app.model
        let ids = try browser.ids(in: browser.day)
        let photo = ids[3]
        model.selectItem(photo)
        await waitUntil { model.selectedItem != nil }
        await model.setSelectedItemLabel(.red)
        model.toggleFilterLabel(.red)
        await model.waitForAnswer(to: model.filtering.request)
        try #require(browser.shown == [photo])
        await app.settle()

        try app.choose("Go to Folder", in: try await app.menu(kind))
        await waitUntil { model.openContents?.folder?.id == browser.day.id }
        await app.settle()
        #expect(browser.shown == ids)
        #expect(model.filtering.chosen.isEmpty)
        #expect(model.selection == MediaSelection(photo))
        #expect(model.loupe == nil)
        #expect(try app.showsWholeCell(ofItem: 3))
        #expect(try app.selectedCells(in: app.grid()) == [3])
        let tree = try app.folderTree()
        #expect(model.selectedFolderIDs == [browser.day.id])
        let cell = tree.view(atColumn: 0, row: tree.selectedRow, makeIfNecessary: true) as? OutlineRowCellView
        #expect(cell?.titleText == "Day")
    }

    @Test func goToFolderIsOnlyForPhotosOfOtherFolders() async throws {
        let (browser, app) = try await openTripWithSubfolders()
        defer { browser.remove(); app.close() }
        for (folder, isOther) in [(browser.day, true), (browser.trip, false)] {
            let first: Int64 = try #require(try browser.ids(in: folder).first)
            app.model.selectItem(first)
            await waitUntil { app.model.selectedItem != nil }
            await app.settle()
            #expect(menuTitles(try await app.menu(.context)).contains("Go to Folder") == isOther)
            let inMenuBar = try #require(try await app.menu(.menuBar).items.first { $0.title == "Go to Folder" })
            #expect(inMenuBar.isEnabled == isOther)
        }
    }

    @Test func aFolderThatCannotBeOpenedLeavesTheSelection() async throws {
        let (browser, app) = try await openTripWithSubfolders()
        defer { browser.remove(); app.close() }
        let model = app.model
        let day = try browser.ids(in: browser.day)
        let trip = try browser.ids(in: browser.trip)
        model.selection = MediaSelection([trip[0], day[0]], activeID: day[0])
        await waitUntil { model.selectedItem != nil }
        await app.settle()
        let (selection, shown) = (model.selection, browser.shown)
        let menu = try await app.menu(.context)
        browser.catalog.setOrderFailure(CatalogError.storageFailure)
        try app.choose("Go to Folder", in: menu)
        await waitUntil { model.sortError != nil }
        browser.catalog.setOrderFailure(nil)
        await waitUntil { model.openContents != nil }
        #expect(model.openContents?.folder?.id == browser.trip.id)
        #expect(browser.shown == shown)
        #expect(model.selection.itemIDs == selection.itemIDs && model.selectedItemID == day[0])
    }

    @Test(arguments: [true, false])
    func goToFolderDoesNothingForAPhotoThatIsntThereByNow(isGone: Bool) async throws {
        // Without it, an item of a menu does nothing.
        _ = NSApplication.shared
        let browser = try await ShuffledBrowser(order: .filename, showsSubfolders: true)
        defer { browser.remove() }
        let model = browser.model
        let photo = try #require(try browser.ids(in: browser.day).first)
        let first: Int64 = try #require(try browser.ids(in: browser.trip).first)
        model.selectItem(first)
        let selection = model.selection
        let item = try browser.item(photo)
        let menu = model.makePhotoMenu(for: photo, isGone ? item : try anotherPhoto(for: item))
        menu.update()
        let contents = try #require(model.folderContents)
        contents.loadedItems.insert(item)
        if isGone {
            model.showFolderContents(FolderContents(
                folder: try #require(contents.folder),
                snapshot: contents.snapshot.keeping(Set(browser.shown).subtracting([photo])), items: []))
        }
        menu.performActionForItem(at: menu.indexOfItem(withTitle: "Go to Folder"))
        await waitUntil { model.mediaActionError != nil || model.folderContents?.folder?.id == browser.day.id }
        #expect(model.openContents?.folder?.id == browser.trip.id)
        #expect(model.selection == selection)
        #expect(model.mediaActionMessage?.contains("has moved or changed") == true)
    }

    /// The first photo is on the page that is read with the folder, the other one isn't.
    @Test(arguments: [0, 3])
    func goToFolderNeverSelectsAnotherPhoto(position: Int) async throws {
        let browser = try await ShuffledBrowser(order: .filename, showsSubfolders: true)
        defer { browser.remove() }
        let model = browser.model
        let photo = try browser.ids(in: browser.day)[position]
        // The catalog knows already that its item stands for another one, the window doesn't yet.
        let seen = try anotherPhoto(for: try browser.item(photo))
        try #require(model.folderContents).loadedItems.insert(seen)
        await model.goToFolder(of: seen)
        #expect(model.openContents?.folder?.id == browser.day.id)
        await waitUntil { model.selection.isEmpty }
        #expect(model.selection.isEmpty)
    }
}
#endif
