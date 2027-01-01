// Scenarios: features/browsing/media-item-actions.feature, features/labeling/color-labels.feature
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

    /// What VoiceOver finds under this name. In Loupe view, this shows the photo first.
    func element(of name: String, in place: PhotoPlace) async throws -> NSView {
        if place == .loupe {
            model.selectItem(try id(name))
            model.openLoupe()
            await waitUntil { self.largePhoto?.accessibilityLabel()?.hasPrefix(name) == true }
            await settle()
        }
        return try selectedElement(name, in: place)
    }

    private func selectedElement(_ name: String, in place: PhotoPlace) throws -> NSView {
        if place == .loupe {
            let photo = try #require(largePhoto)
            #expect(photo.accessibilityRole() == .image)
            return photo
        }
        return try #require(try photos(in: place).visibleItems().map(\.view).first {
            $0.accessibilityRole() == .group && $0.accessibilityLabel()?.hasPrefix(name) == true
        }, "\(name)")
    }

    /// The menu that a right-click opens in the middle of what VoiceOver finds under this
    /// name. That is also where VoiceOver clicks.
    func menu(of name: String, in place: PhotoPlace) async throws -> NSMenu {
        try menu(at: await element(of: name, in: place))
    }

    /// The same, without selecting only this photo before.
    func menuOfSelected(_ name: String, in place: PhotoPlace) async throws -> NSMenu {
        if place == .loupe {
            await waitUntil { self.largePhoto?.accessibilityLabel()?.hasPrefix(name) == true }
        }
        return try menu(at: selectedElement(name, in: place))
    }

    private func menu(at element: NSView) throws -> NSMenu {
        let frame = window.convertFromScreen(element.accessibilityFrame())
        return try #require(try menu(onRightClickAt: NSPoint(x: frame.midX, y: frame.midY)))
    }

    /// What a check for changes does that finds the photos in another order and reads their
    /// details again.
    func refresh() async throws {
        let contents = try #require(model.folderContents)
        model.folderContents = OpenFolderContents(
            folder: try #require(contents.folder),
            snapshot: try MediaIDSnapshot(folderID: try #require(contents.folder).id, itemIDs: contents.snapshot.itemIDs.reversed()),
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

/// This item needs several photos, so it is gray for a single one.
private let ofActivePhoto = "Add Keywords of Active Photo"
private let onlyOne = "Select more photos. They get the keywords that the active one has."

extension WindowTests {
    @Test(arguments: [(PhotoPlace.grid, false), (.filmstrip, false), (.filmstrip, true), (.loupe, true)])
    func aRightClickIsAboutTheClickedPhoto(place: PhotoPlace, isLoupe: Bool) async throws {
        let app = try await openApp()
        defer { app.close() }
        let model = app.model
        let both = [try app.id("beach.jpg"), try app.id("sunset.jpg")]
        model.selectItem(both[0])
        model.toggleItem(both[1])
        // The large photo is always the active one. In the filmstrip, the click makes it that.
        if place == .loupe { model.chooseItem(both[1]) }
        if isLoupe { model.openLoupe() }
        await app.settle()
        let photo = try await app.menuOfSelected("sunset.jpg", in: place)
        #expect(menuTitles(photo) == [
            "Color Label for 2 Photos", "Rating for 2 Photos", "Add Keywords to 2 Photos…",
            "Add Keywords of Active Photo to 1 Other", "-", "Reveal in Finder",
        ])
        #expect(grayItems(photo).isEmpty)
        #expect(Set(model.selection.itemIDs) == Set(both) && model.selectedItemID == both[1])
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
        // The cells touch, so only the edge of the view belongs to no photo.
        let edge = NSPoint(x: cell.minX - 5, y: cell.midY)
        let hit = try #require(app.window.contentView?.superview?.hitTest(edge))
        try #require(hit === view, "a place beside the first photo")
        #expect(try app.menu(onRightClickAt: edge) == nil)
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
        #expect(menuTitles(menu).contains("Reveal in Finder") && grayItems(menu).keys.sorted() == [ofActivePhoto])
        try app.choose("Open in External Player", in: menu)
        await waitUntil { !performer.performed.isEmpty || app.model.mediaActionError != nil }
        #expect(performer.performed.first?.item.displayName == "clip.mkv")
    }

    @Test func onlyWhatFitsEveryPhotoIsThereWhileTheDetailsAreLoading() throws {
        let model = AppModel(openEnvironment: { throw AppStartupError.unexpected })
        let contents = OpenFolderContents(
            folder: try Folder(
                id: 1, volumeID: 1, parentID: nil, path: try RelativePath("Library"), indexState: .indexed,
                lastCheckedAt: 1_000),
            snapshot: try MediaIDSnapshot(folderID: 1, itemIDs: [7]), loadedItems: LoadedMediaItems())
        model.folderContents = contents
        model.selectedSource = .folder(1)
        model.selectItem(7)
        let click = try #require(NSEvent.mouseEvent(
            with: .rightMouseDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
            context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        var menus = [try #require(LoupePhotoView(model: model).menu(for: click))]
        for isFilmstrip in [false, true] {
            let coordinator = ThumbnailGridView.Coordinator(model: model, isHorizontal: isFilmstrip)
            coordinator.update(
                source: .folder(1), snapshot: contents.snapshot, snapshotRevision: 1, loadedItems: contents.loadedItems,
                selection: model.selection, accessibilityLabel: "Items")
            menus.append(try #require(coordinator.makeContextMenu(for: IndexPath(item: 0, section: 0))))
        }
        for menu in menus {
            #expect(menuTitles(menu)
                == ["Color Label", "Rating", "Add Keywords…", "Add Keywords of Active Photo", "-", "Reveal in Finder"])
            #expect(grayItems(menu) == [
                "Add Keywords of Active Photo": "Select more photos. They get the keywords that the active one has.",
                "Reveal in Finder": "The details of this photo are still loading.",
            ])
        }
    }

    @Test(arguments: PhotoPlace.allCases, [false, true])
    func theTitlesSayForHowManyPhotos(place: PhotoPlace, showsRightPanel: Bool) async throws {
        let app = try await openApp()
        defer { app.close() }
        let model = app.model
        model.showsRightPanel = showsRightPanel
        try model.select(["beach.jpg", "sunset.jpg", "notes.xyz", "harbor.jpg"])
        model.chooseItem(try app.id("harbor.jpg"))
        if place == .loupe { model.openLoupe() }
        if showsRightPanel { await waitUntil { model.shownKeywords != nil } }
        await app.settle()
        let menu = try await app.menuOfSelected("harbor.jpg", in: place)
        #expect(menuTitles(menu) == [
            "Color Label for 4 Photos", "Rating for 3 Photos", "Add Keywords to 3 Photos…",
            // It has none to give, so there is no number.
            "Add Keywords of Active Photo", "-", "Reveal in Finder",
        ])
        #expect(model.selection.count == 4)
    }

    @Test(arguments: PhotoPlace.allCases)
    func aLabelFromTheMenuCanBeUndone(place: PhotoPlace) async throws {
        let app = try await openApp()
        defer { app.close() }
        let model = app.model
        let names = ["beach.jpg", "sunset.jpg"]
        try model.select(names)
        model.chooseItem(try app.id("sunset.jpg"))
        if place == .loupe { model.openLoupe() }
        await app.settle()
        let title = "Color Label for 2 Photos"
        let menu = try await app.menuOfSelected("sunset.jpg", in: place)
        #expect(checkedItems(in: title, of: menu) == [])
        try app.choose("Green label", in: try #require(menu.items.first { $0.title == title }?.submenu))
        await model.newestChange?.value
        func saved() throws -> [ChidoriDomain.Label?] {
            let store = try #require(model.environment).catalogStore
            return try names.map { name in try store.mediaItems(ids: [app.id(name)]).first?.colorLabel }
        }
        #expect(try saved() == [.green, .green])
        let now = try await app.menuOfSelected("sunset.jpg", in: place)
        #expect(checkedItems(in: title, of: now) == ["Green label"])
        await model.takeBack(.undo).value
        #expect(try saved() == [.red, .yellow])
    }

    @Test func aLabelNeverGoesToOtherPhotosThanTheTitleSaid() async throws {
        let app = try await openApp()
        defer { app.close() }
        let model = app.model
        try model.select(["beach.jpg", "sunset.jpg"])
        await app.settle()
        let menu = try await app.menuOfSelected("sunset.jpg", in: .grid)
        // As when a check finds that the photo is gone.
        model.deselectItems([try app.id("beach.jpg")])
        try app.choose("Green label", in: try #require(menu.items.first?.submenu))
        await waitUntil { model.labelError != nil || model.newestChange != nil }
        await model.newestChange?.value
        #expect(model.labelError == .itemsMoved)
        #expect(model.folderContents?.items.filter { $0.colorLabel == .green }.map(\.displayName) == ["harbor.jpg"])
    }

    @Test(arguments: PhotoPlace.allCases)
    func addKeywordsGoesToTheField(place: PhotoPlace) async throws {
        let app = try await openApp()
        defer { app.close() }
        app.window.isInFront = true
        try #require(!app.model.showsRightPanel)
        let menu = try await app.menu(of: "beach.jpg", in: place)
        try app.choose("Add Keywords…", in: menu)
        await waitUntil { app.isInKeywordField }
        #expect(app.model.showsRightPanel)
        #expect(app.model.itemsForKeywords == [try app.id("beach.jpg")])
    }

    @Test func whatIsOffForAMomentSaysWhy() async throws {
        let app = try await openApp()
        defer { app.close() }
        app.model.isPerformingMediaItemAction = true
        #expect(grayItems(try await app.menu(of: "beach.jpg", in: .grid))
            == ["Reveal in Finder": "chidori is still busy with another file or folder.", ofActivePhoto: onlyOne])
        app.model.isPerformingMediaItemAction = false
        app.model.refusedChanges.readCount = 1
        #expect(grayItems(try await app.menu(of: "beach.jpg", in: .grid))
            == Dictionary(uniqueKeysWithValues: ["Color Label", "Rating", ofActivePhoto].map {
                ($0, "An earlier change to the photos isn't finished yet.")
            }))
        app.model.refusedChanges.readCount = 0
        #expect(grayItems(try await app.menu(of: "beach.jpg", in: .grid)) == [ofActivePhoto: onlyOne])
    }

    @Test(arguments: [PhotoPlace.grid, .filmstrip])
    func aKeyOpensTheMenuOfTheActivePhoto(place: PhotoPlace) async throws {
        let app = try await openApp()
        defer { app.close() }
        try await app.showPhotos(200)
        let view = try #require(try app.photos(in: place) as? ThumbnailCollectionView)
        try #require(app.window.makeFirstResponder(view))
        let ids = try #require(app.model.folderContents).snapshot.itemIDs
        #expect(try app.menu { view.showContextMenuForSelection(nil) } == nil, "no photo is active")
        #expect(app.model.selection.isEmpty)

        app.model.selection = MediaSelection([ids[0], ids[150]], activeID: ids[150])
        await app.settle()
        for isScrolledAway in [false, true] {
            if isScrolledAway {
                view.scroll(.zero)
                await app.settle()
                try #require(!view.indexPathsForVisibleItems().contains([0, 150]))
            }
            let menu = try #require(try app.menu { view.showContextMenuForSelection(nil) }, "\(isScrolledAway)")
            #expect(menuTitles(menu).first == "Color Label for 2 Photos")
            #expect(app.model.selectedItemID == ids[150])
            #expect(view.selectionAnchorRect == .zero, "the place is only for this menu")
            await app.settle()
            #expect(view.indexPathsForVisibleItems().contains([0, 150]))
        }
    }

    @Test(arguments: PhotoPlace.allCases)
    func voiceOverOpensTheMenuOfAPhoto(place: PhotoPlace) async throws {
        let app = try await openApp()
        defer { app.close() }
        try await app.select("beach.jpg")
        let element = try await app.element(of: "clip.mkv", in: place)
        var isDone = false
        let menu = try #require(try app.menu { isDone = element.accessibilityPerformShowMenu() })
        #expect(isDone)
        let keywords = place == .loupe ? ["Add Keywords…", ofActivePhoto] : ["Select and Add Keywords…"]
        #expect(menuTitles(menu) == ["Color Label", "Rating"] + keywords + ["-", "Reveal in Finder", "Open in External Player"])
        // Loupe view showed it before.
        #expect(app.model.selectedItemID == (try app.id(place == .loupe ? "clip.mkv" : "beach.jpg")))
    }
}
#endif
