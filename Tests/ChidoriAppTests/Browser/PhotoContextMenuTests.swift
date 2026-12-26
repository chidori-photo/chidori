// Scenarios: features/browsing/media-item-actions.feature
#if DEBUG
import AppKit
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

private let titles: [MediaItemBrowserAction: String] = [
    .revealInFinder: "Reveal in Finder", .openVideoExternally: "Open in External Player",
]

/// Where a photo has its menu.
enum PhotoPlace: CaseIterable {
    case grid, filmstrip, loupe
}

@MainActor
private extension HostedApp {
    func id(_ name: String) throws -> Int64 {
        try #require(model.folderContents?.items.first { $0.displayName == name }, "\(name)").id
    }

    func photos(in place: PhotoPlace) throws -> NSCollectionView {
        place == .filmstrip ? try #require(filmstrip) : try grid()
    }

    /// The menu that a right-click opens in the middle of what VoiceOver finds under this
    /// name. That is also where VoiceOver clicks.
    func menu(of name: String, in place: PhotoPlace) async throws -> NSMenu {
        let element: NSView
        if place == .loupe {
            model.selectItem(try id(name))
            model.openLoupe()
            await waitUntil { self.largePhoto?.accessibilityLabel()?.hasPrefix(name) == true }
            await settle()
            element = try #require(largePhoto)
            #expect(element.accessibilityRole() == .image)
        } else {
            element = try #require(try photos(in: place).visibleItems().map(\.view).first {
                $0.accessibilityRole() == .group && $0.accessibilityLabel()?.hasPrefix(name) == true
            }, "\(name)")
        }
        let frame = window.convertFromScreen(element.accessibilityFrame())
        return try #require(try menu(onRightClickAt: NSPoint(x: frame.midX, y: frame.midY)), "\(name)")
    }

    /// What a check for changes does that finds the photos in another order and reads their
    /// details again.
    func refresh() async throws {
        let contents = try #require(model.folderContents)
        model.folderContents = OpenFolderContents(
            folder: contents.folder,
            snapshot: try MediaIDSnapshot(folderID: contents.folder.id, itemIDs: contents.snapshot.itemIDs.reversed()),
            loadedItems: LoadedMediaItems(contents.items))
        model.folderSnapshotRevision += 1
        await settle()
    }
}

@MainActor
private func openApp(_ performer: FakeMediaItemActionPerformer = .init()) async throws -> HostedApp {
    await HostedApp(
        try makeLoupeModel(NumberedPhotoLoader(), performer: performer), size: NSSize(width: 1_200, height: 850))
}

extension WindowTests {
    @Test(arguments: [PhotoPlace.grid, .filmstrip])
    func aRightClickIsAboutTheClickedPhoto(place: PhotoPlace) async throws {
        let app = try await openApp()
        defer { app.close() }
        let model = app.model
        let both = [try app.id("beach.jpg"), try app.id("sunset.jpg")]
        model.selectItem(both[0])
        model.toggleItem(both[1])
        await app.settle()
        let photo = try await app.menu(of: "sunset.jpg", in: place)
        #expect(photo.items.map(\.title) == ["Reveal in Finder", "Open in External Player"])
        #expect(photo.items.map(\.isEnabled) == [true, false])
        #expect(Set(model.selection.itemIDs) == Set(both) && model.selectedItemID == both[1])

        // Outside of the selection.
        let video = try await app.menu(of: "clip.mkv", in: place)
        #expect(video.items.map(\.isEnabled) == [true, true])
        #expect(model.selection == MediaSelection(try app.id("clip.mkv")))
    }

    @Test(arguments: [PhotoPlace.grid, .filmstrip])
    func aRightClickBesideThePhotosOpensNoMenu(place: PhotoPlace) async throws {
        let app = try await openApp()
        defer { app.close() }
        let model = app.model
        model.selectItem(try app.id("beach.jpg"))
        model.toggleItem(try app.id("sunset.jpg"))
        await app.settle()
        let selection = model.selection
        let view = try app.photos(in: place)
        let cell = try app.cellFrame(ofItem: 0, in: view)
        let gap = NSPoint(x: cell.maxX + 2, y: cell.midY)
        let hit = try #require(app.window.contentView?.superview?.hitTest(gap))
        try #require(hit === view, "a place between two photos")
        #expect(try app.menu(onRightClickAt: gap) == nil)
        #expect(model.selection == selection)
    }

    @Test(arguments: PhotoPlace.allCases, MediaItemBrowserAction.allCases)
    func anOpenMenuStaysAboutTheClickedPhotoAfterARefresh(place: PhotoPlace, action: MediaItemBrowserAction) async throws {
        let performer = FakeMediaItemActionPerformer()
        let app = try await openApp(performer)
        defer { app.close() }
        let menu = try await app.menu(of: "clip.mkv", in: place)
        try await app.refresh()
        try await app.select("beach.jpg")
        try app.choose(try #require(titles[action]), in: menu)
        await waitUntil { !performer.performed.isEmpty || app.model.mediaActionError != nil }
        #expect(performer.performed.map(\.item.displayName) == ["clip.mkv"])
        #expect(performer.performed.map(\.action) == [action])
        #expect(app.model.selectedItemID == (try app.id("beach.jpg")))
    }

    /// The key itself belongs to macOS, which then asks the view with the keyboard for this.
    @Test func aKeyOpensTheMenuOfTheLargePhoto() async throws {
        let performer = FakeMediaItemActionPerformer()
        let app = try await openApp(performer)
        defer { app.close() }
        _ = try await app.menu(of: "clip.mkv", in: .loupe)
        let focused = try #require(app.window.firstResponder)
        #expect(focused === app.largePhoto)
        let menu = try #require(try app.menu { focused.showContextMenuForSelection(nil) })
        #expect(menu.items.map(\.isEnabled) == [true, true])
        try app.choose("Open in External Player", in: menu)
        await waitUntil { !performer.performed.isEmpty || app.model.mediaActionError != nil }
        #expect(performer.performed.first?.item.displayName == "clip.mkv")
    }

    @Test func nothingCanBeChosenWhileTheDetailsAreLoading() throws {
        let model = AppModel(openEnvironment: { throw AppStartupError.unexpected })
        let contents = OpenFolderContents(
            folder: try Folder(
                id: 1, volumeID: 1, parentID: nil, path: try RelativePath("Library"), indexState: .indexed,
                lastCheckedAt: 1_000),
            snapshot: try MediaIDSnapshot(folderID: 1, itemIDs: [7]), loadedItems: LoadedMediaItems())
        model.folderContents = contents
        model.selectedFolderID = 1
        model.selectItem(7)
        let click = try #require(NSEvent.mouseEvent(
            with: .rightMouseDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
            context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        var menus = [try #require(LoupePhotoView(model: model).menu(for: click))]
        for isFilmstrip in [false, true] {
            let coordinator = ThumbnailGridView.Coordinator(model: model, isHorizontal: isFilmstrip)
            coordinator.update(
                folderID: 1, snapshot: contents.snapshot, snapshotRevision: 1, loadedItems: contents.loadedItems,
                selection: model.selection, accessibilityLabel: "Items")
            menus.append(try #require(coordinator.makeContextMenu(for: IndexPath(item: 0, section: 0))))
        }
        for menu in menus {
            #expect(menuTitles(menu) == ["Reveal in Finder", "Open in External Player"])
            #expect(menu.items.map(\.isEnabled) == [false, false])
        }
    }
}
#endif
