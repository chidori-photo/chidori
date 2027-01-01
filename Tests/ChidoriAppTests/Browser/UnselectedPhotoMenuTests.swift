// Scenarios: features/browsing/media-item-actions.feature, features/browsing/selection.feature,
// features/labeling/color-labels.feature
#if DEBUG
import AppKit
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

private let places = [PhotoPlace.grid, .filmstrip]

/// The app with beach.jpg and sunset.jpg selected, of which the second one is active.
@MainActor
private func openApp(_ performer: FakeMediaItemActionPerformer = .init()) async throws -> HostedApp {
    let app = await HostedApp(
        try makeLoupeModel(NumberedPhotoLoader(), performer: performer), size: NSSize(width: 1_600, height: 850))
    try app.model.select(["beach.jpg", "sunset.jpg"])
    app.model.chooseItem(try app.itemID("sunset.jpg"))
    await app.settle()
    return app
}

@MainActor
private extension HostedApp {
    func itemID(_ name: String) throws -> Int64 {
        try #require(model.folderContents?.items.first { $0.displayName == name }, "\(name)").id
    }

    func list(_ place: PhotoPlace) throws -> NSCollectionView {
        place == .filmstrip ? try #require(filmstrip) : try grid()
    }

    /// Right-clicks a photo.
    func menu(
        of name: String, in place: PhotoPlace, whileOpen: ((NSMenu) throws -> Void)? = nil
    ) throws -> NSMenu {
        let index = try #require(model.folderContents?.snapshot.itemIDs.firstIndex(of: itemID(name)))
        let cell = try cellFrame(ofItem: index, in: list(place))
        return try #require(try menu(onRightClickAt: NSPoint(x: cell.midX, y: cell.midY), whileOpen: whileOpen))
    }

    /// The photos with the outline of an open menu, in the grid and in the filmstrip.
    func outlined() throws -> [PhotoPlace: [Int64]] {
        var found: [PhotoPlace: [Int64]] = [:]
        for place in places {
            // Loupe view takes the place of the grid.
            guard let view = place == .filmstrip ? filmstrip : try? grid() else { continue }
            let cells = view.visibleItems().compactMap { $0 as? ThumbnailCollectionItem }
            let ids = cells.filter(\.isOutlinedForMenu).compactMap(\.representedItemID)
            if !ids.isEmpty { found[place] = ids }
        }
        return found
    }

    /// Shows these photos in this order, as after a check for changes. Without waiting,
    /// because a menu is open.
    func show(_ ids: [Int64]) throws {
        let contents = try #require(model.folderContents)
        let snapshot = try MediaIDSnapshot(folderID: try #require(contents.folder).id, itemIDs: ids)
        model.folderContents = OpenFolderContents(
            folder: try #require(contents.folder), snapshot: snapshot,
            loadedItems: LoadedMediaItems(contents.items.filter { ids.contains($0.id) }))
        model.folderSnapshotRevision += 1
        for place in places {
            let view = try list(place)
            (view.dataSource as? ThumbnailGridView.Coordinator)?.update(
                source: contents.source, snapshot: snapshot, snapshotRevision: model.folderSnapshotRevision,
                loadedItems: try #require(model.folderContents).loadedItems, selection: model.selection,
                accessibilityLabel: try #require(view.accessibilityLabel()))
            view.layoutSubtreeIfNeeded()
        }
    }

    func chooseLabel(_ title: String, in menu: NSMenu) throws {
        try choose(title, in: try #require(menu.items.first { $0.title == "Color Label" }?.submenu))
    }
}

extension WindowTests {
    @Test(arguments: places)
    func theMenuOfAnUnselectedPhotoKeepsTheSelection(place: PhotoPlace) async throws {
        let app = try await openApp()
        defer { app.close() }
        let selection = app.model.selection
        let menu = try app.menu(of: "clip.mkv", in: place)
        #expect(menuTitles(menu) == ["Color Label", "Rating", "Select and Add Keywords…", "-", "Reveal in Finder", "Open in External Player"])
        #expect(checkedItems(in: "Color Label", of: menu) == ["Purple label"])
        #expect(app.model.selection == selection)
        await app.settle()
        #expect(app.model.selection == selection)
    }

    @Test(arguments: places)
    func anOpenMenuOutlinesThePhotoItIsAbout(place: PhotoPlace) async throws {
        let app = try await openApp()
        defer { app.close() }
        // The second time, the photo is another one.
        for name in ["clip.mkv", "harbor.jpg"] {
            let id = try app.itemID(name)
            _ = try app.menu(of: name, in: place) { menu in
                #expect(try app.outlined() == [place: [id]])
                let click = try #require(NSEvent.mouseEvent(
                    with: .rightMouseDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
                    context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
                let labels = try #require(menu.items.first?.submenu)
                try app.list(place).didCloseMenu(labels, with: click)
                #expect(try app.outlined() == [place: [id]], "only the submenu closed")
            }
            #expect(try app.outlined() == [:], "closed")
        }
        _ = try app.menu(of: "beach.jpg", in: place) { _ in
            let outlined = try app.outlined()
            #expect(outlined == [:], "a selected photo")
        }
        // Opened by a key: about the selection.
        let view = try app.list(place)
        var opened = 0
        _ = try app.menu(whileOpen: { _ in
            opened += 1
            #expect((try? app.outlined()) == [:])
        }, openedBy: { view.showContextMenuForSelection(nil) })
        #expect(opened == 1)
    }

    @Test(arguments: places)
    func theOutlineOfAMenuStaysWithItsPhoto(place: PhotoPlace) async throws {
        let app = try await openApp()
        defer { app.close() }
        let id = try app.itemID("clip.mkv")
        let ids = try #require(app.model.folderContents).snapshot.itemIDs
        _ = try app.menu(of: "clip.mkv", in: place) { _ in
            // Not further away, or the filmstrip doesn't show it.
            try app.show(ids.prefix(6).reversed() + ids.dropFirst(6))
            #expect(try app.outlined() == [place: [id]], "at another place")
            try app.show(ids.filter { $0 != id })
            #expect(try app.outlined() == [:], "gone")
        }
        #expect(try app.outlined() == [:])
    }

    @Test(arguments: places)
    func voiceOverOpensTheMenuOfAnUnselectedPhoto(place: PhotoPlace) async throws {
        let app = try await openApp()
        defer { app.close() }
        let spoken = RecordedAnnouncements()
        defer { spoken.stop() }
        let selection = app.model.selection
        let id = try app.itemID("clip.mkv")
        let view = try app.list(place)
        let cell = try #require(view.visibleItems().first { ($0 as? ThumbnailCollectionItem)?.representedItemID == id })
        var outlined: [PhotoPlace: [Int64]]?
        _ = try #require(try app.menu(whileOpen: { _ in outlined = try? app.outlined() }, openedBy: {
            #expect(cell.view.accessibilityPerformShowMenu())
        }))
        #expect(outlined == [place: [id]])
        #expect(try app.outlined() == [:])
        #expect(await spoken.said(in: app) == ["Menu for clip.mkv, which isn't selected"])
        #expect(app.model.selection == selection)

        _ = try app.menu(of: "beach.jpg", in: place) { _ in }
        #expect(await spoken.said(in: app) == ["2 selected, beach.jpg is active"], "about the selection")
    }

    @Test func theMenuOfAnotherPhotoInTheFilmstripKeepsTheLargePhoto() async throws {
        let app = try await openApp()
        defer { app.close() }
        app.model.openLoupe()
        await waitUntil { app.largePhoto?.accessibilityLabel()?.hasPrefix("sunset.jpg") == true }
        await app.settle()
        let selection = app.model.selection
        let menu = try app.menu(of: "harbor.jpg", in: .filmstrip)
        try app.chooseLabel("Red label", in: menu)
        await app.model.newestChange?.value
        await app.settle()
        #expect(app.model.selection == selection)
        #expect(app.largePhoto?.accessibilityLabel()?.hasPrefix("sunset.jpg") == true)
        #expect(try app.model.savedLabels()["harbor.jpg"] == .red)
        #expect(try app.model.savedLabels()["sunset.jpg"] == .yellow)
    }

    @Test(arguments: places, [false, true])
    func aLabelFromTheMenuOfAnUnselectedPhotoIsOnlyForIt(place: PhotoPlace, selectsOthers: Bool) async throws {
        let app = try await openApp()
        defer { app.close() }
        let model = app.model
        let before = try app.model.savedLabels()
        let menu = try app.menu(of: "clip.mkv", in: place)
        if selectsOthers {
            // Also if the photo itself is among them.
            try model.select(["harbor.jpg", "clip.mkv"])
        }
        let selection = model.selection
        try app.chooseLabel("Green label", in: menu)
        await waitUntil { model.labelError != nil || model.newestChange != nil }
        await model.newestChange?.value
        #expect(model.labelError == nil)
        #expect(try app.model.savedLabels() == before.merging(["clip.mkv": .green]) { $1 })
        #expect(model.selection == selection)
        await model.takeBack(.undo).value
        #expect(try app.model.savedLabels() == before)
    }

    @Test(arguments: places)
    func actionsOfTheMenuOfAnUnselectedPhotoAreForIt(place: PhotoPlace) async throws {
        let performer = FakeMediaItemActionPerformer()
        let app = try await openApp(performer)
        defer { app.close() }
        let selection = app.model.selection
        for (count, title) in ["Reveal in Finder", "Open in External Player"].enumerated() {
            try app.choose(title, in: try app.menu(of: "clip.mkv", in: place))
            await waitUntil { performer.performed.count > count || app.model.mediaActionError != nil }
            await waitUntil { !app.model.isPerformingMediaItemAction }
        }
        #expect(performer.performed.map(\.item.displayName) == ["clip.mkv", "clip.mkv"])
        #expect(app.model.selection == selection)
    }

    @Test(arguments: places)
    func addKeywordsInTheMenuOfAnUnselectedPhotoSelectsOnlyIt(place: PhotoPlace) async throws {
        let app = try await openApp()
        defer { app.close() }
        app.window.isInFront = true
        let model = app.model
        try await app.showPhotos(200)
        // The panel is there already, so that only the selection could move the photos.
        model.showsRightPanel = true
        let ids = try #require(model.folderContents).snapshot.itemIDs
        model.selection = MediaSelection([ids[0], ids[1]], activeID: ids[1])
        await app.settle()
        let view = try app.list(place)
        let clip = try #require(view.enclosingScrollView).contentView
        // The last ones in view can be cut off, or under the toolbar of the grid.
        let area = place == .filmstrip ? view.convert(view.visibleRect, to: nil) : try app.uncoveredGridFrame()
        let whole = try view.indexPathsForVisibleItems().map(\.item).filter {
            area.contains(try app.cellFrame(ofItem: $0, in: view))
        }
        let index = try #require(whole.max())
        let name = "photo-\(index + 1).jpg"
        let menu = try app.menu(of: name, in: place)
        let origin = clip.bounds.origin
        try app.choose("Select and Add Keywords…", in: menu)
        await waitUntil { app.isInKeywordField }
        await app.settle()
        #expect(model.selection == MediaSelection(ids[index]))
        #expect(model.itemsForKeywords == [ids[index]])
        #expect(clip.bounds.origin == origin, "the photo stays under the pointer")
    }

    @Test func addKeywordsNeverGoesToTheSelectionInstead() async throws {
        let app = try await openApp()
        defer { app.close() }
        let model = app.model
        let menu = try app.menu(of: "harbor.jpg", in: .grid)
        let gone = try app.itemID("harbor.jpg")
        try app.show(try #require(model.folderContents).snapshot.itemIDs.filter { $0 != gone })
        await app.settle()
        let selection = model.selection
        try app.choose("Select and Add Keywords…", in: menu)
        await waitUntil { model.keywordError != nil || app.isInKeywordField }
        #expect(model.keywordError == .itemMoved)
        #expect(model.selection == selection)
        #expect(!model.showsRightPanel)
    }

    @Test(arguments: places, ["Reveal in Finder", "Open in External Player"])
    func anActionForAPhotoThatIsGoneByNowDoesNothing(place: PhotoPlace, title: String) async throws {
        let performer = FakeMediaItemActionPerformer()
        let app = try await openApp(performer)
        defer { app.close() }
        let model = app.model
        let menu = try app.menu(of: "clip.mkv", in: place)
        let gone = try app.itemID("clip.mkv")
        try app.show(try #require(model.folderContents).snapshot.itemIDs.filter { $0 != gone })
        let selection = model.selection
        try app.choose(title, in: menu)
        await waitUntil { model.mediaActionError != nil || !performer.performed.isEmpty }
        #expect(performer.performed.isEmpty)
        #expect(model.mediaActionMessage?.hasPrefix("“clip.mkv”: That photo or video has moved or changed.") == true)
        #expect(model.selection == selection)
    }
}

@MainActor
@Test func theMenuOfAnUnselectedPhotoThatIsStillLoadingLabelsIt() async throws {
    // Without it, an item of a menu does nothing.
    _ = NSApplication.shared
    let folder = try await LargeFolder(names: (0..<6).map { "\($0).jpg" })
    defer { folder.remove() }
    let model = folder.model
    let ids = try #require(model.folderContents).snapshot.itemIDs
    model.selectItem(ids[0])
    let selection = model.selection
    try #require(model.folderContents?.loadedItems[ids[5]] == nil)
    let menu = model.makePhotoMenu(for: ids[5], nil)
    menu.update()
    let labels = try #require(menu.items.first?.submenu)
    labels.update()
    labels.performActionForItem(at: labels.indexOfItem(withTitle: "Green label"))
    await waitUntil { model.labelError != nil || model.newestChange != nil }
    await model.newestChange?.value
    #expect(model.labelError == nil)
    let items = try folder.environment.catalogStore.mediaItems(ids: ids)
    #expect(items.filter { $0.colorLabel != nil }.map(\.id) == [ids[5]])
    #expect(model.selection == selection)
}

/// An item can stand for another photo by the time of the choice, with the same ID.
@MainActor
@Test func theMenuOfAPhotoThatIsAnotherOneByNowChangesNothing() async throws {
    // Without it, an item of a menu does nothing.
    _ = NSApplication.shared
    let folder = try await LargeFolder(names: ["1.jpg", "2.jpg"])
    defer { folder.remove() }
    let model = folder.model
    let (selected, clicked) = (try #require(folder.items.first), try #require(folder.items.last))
    model.selectItem(selected.id)
    let selection = model.selection
    let menu = model.makePhotoMenu(for: clicked.id, try anotherPhoto(for: clicked))
    menu.update()
    let labels = try #require(menu.items.first?.submenu)
    labels.update()
    labels.performActionForItem(at: labels.indexOfItem(withTitle: "Green label"))
    await waitUntil { model.labelError != nil || model.newestChange != nil }
    await model.newestChange?.value
    #expect(model.labelError == .itemMoved)
    #expect(try folder.environment.catalogStore.mediaItems(ids: [selected.id, clicked.id]).allSatisfy { $0.colorLabel == nil })

    // The refused label locks the next change until its photos are read again.
    await waitUntil { model.canChangePhotos }
    let ratings = try #require(menu.items.first { $0.title == "Rating" }?.submenu)
    ratings.update()
    ratings.performActionForItem(at: ratings.indexOfItem(withTitle: "Rejected"))
    await model.newestChange?.value
    #expect(model.ratingError == .itemMoved)
    #expect(try model.savedRatings([selected.id, clicked.id]) == [.unrated, .unrated])

    menu.performActionForItem(at: menu.indexOfItem(withTitle: "Select and Add Keywords…"))
    #expect(model.keywordError == .itemMoved)
    #expect(model.selection == selection && !model.showsRightPanel)

    menu.performActionForItem(at: menu.indexOfItem(withTitle: "Reveal in Finder"))
    let performer = try #require(folder.environment.mediaItemActionPerformer as? FakeMediaItemActionPerformer)
    await waitUntil { model.mediaActionError != nil || !performer.performed.isEmpty }
    #expect(performer.performed.isEmpty)
    #expect(model.mediaActionMessage?.contains("has moved or changed") == true)
}
#endif
