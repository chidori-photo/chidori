// Scenarios: features/labeling/color-labels.feature, features/browsing/media-item-actions.feature
#if DEBUG
import AppKit
import SwiftUI
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

/// All photos of the folder selected, of which only the first two are loaded.
@MainActor
private func selectAll(_ labels: [ChidoriDomain.Label?]) async throws -> (LargeFolder, BrowserReadProbe) {
    let folder = try await LargeFolder(names: labels.indices.map { "\($0).jpg" })
    let model = folder.model
    let probe = BrowserReadProbe(base: folder.environment.catalogStore)
    let ids = try #require(model.folderContents).snapshot.itemIDs
    let writer = try #require(probe.base as? any CatalogWriter)
    for (item, label) in zip(try probe.base.mediaItems(ids: ids), labels) {
        _ = try writer.setMediaItemColorLabels([item], label: label)
    }
    model.environment?.getMediaItems = GetMediaItems(store: probe)
    await model.refreshLibrary()
    model.selectAllItems(activating: nil)
    try #require(folder.items.count < labels.count)
    return (folder, probe)
}

private let title = "Color Label for 6 Photos"

/// What a context menu is about.
@MainActor
private func photos(in menu: NSMenu) throws -> PhotosInMenu {
    try #require(menu as? NSHostingMenu<MediaItemMenuItems>).rootView.photos
}

@MainActor
@Test(arguments: [
    ([.red, .red, .red, .red, .red, .red], ["Red label"]),
    ([nil, nil, nil, nil, nil, nil], ["No label"]),
    ([.red, .red, .red, .red, .red, nil], []),
] as [([ChidoriDomain.Label?], [String])])
func aLabelIsCheckedOnlyIfAllSelectedPhotosHaveIt(labels: [ChidoriDomain.Label?], checked: [String]) async throws {
    let (folder, probe) = try await selectAll(labels)
    defer { folder.remove() }
    let gate = ReadGate()
    defer { gate.release() }
    probe.blockLabelReads(with: gate)
    let ids = folder.model.selection.itemIDs
    let photo = try #require(folder.items.first)
    let menu = folder.model.makePhotoMenu(for: photo.id, photo)
    // It is there although the catalog hasn't answered.
    await waitUntil { gate.didEnter }
    #expect(menuTitles(menu) == [title, "Rating", "Add Keywords…", "Add Keywords of Active Photo", "-", "Reveal in Finder"])
    #expect(checkedItems(in: title, of: menu) == [])
    gate.release()
    await (try photos(in: menu)).catalogRead?.value
    // SwiftUI looks for changes only after this function has paused.
    await waitUntilMainThreadIsIdle()
    await waitUntil { checkedItems(in: title, of: menu) == checked }
    #expect(checkedItems(in: title, of: menu) == checked)
    #expect(probe.labelReadsOnMainThread == [false])
    #expect(folder.model.selection.itemIDs == ids)
}

@MainActor
@Test func labelsThatAreLoadedAreNotReadAgain() async throws {
    // The first two are loaded, and say enough.
    let (folder, probe) = try await selectAll([.red, .blue, .red, .red, .red, .red])
    defer { folder.remove() }
    let photo = try #require(folder.items.first)
    let ofAll = folder.model.makePhotoMenu(for: photo.id, photo)
    #expect(checkedItems(in: title, of: ofAll) == [])
    folder.model.selectItem(photo.id)
    let ofOne = folder.model.makePhotoMenu(for: photo.id, photo)
    #expect(checkedItems(in: "Color Label", of: ofOne) == ["Red label"])
    await (try photos(in: ofAll)).catalogRead?.value
    await (try photos(in: ofOne)).catalogRead?.value
    #expect(probe.labelReadsOnMainThread.isEmpty)
}

/// The window knows only the kind of files that are loaded. The panel asks the catalog.
@MainActor
@Test func theRightPanelKnowsHowManyPhotosCanGetKeywords() async throws {
    let folder = try await LargeFolder(names: ["1.jpg", "2.jpg", "3.jpg", "4.jpg", "5.xyz", "6.xyz"])
    defer { folder.remove() }
    let model = folder.model
    model.selectAllItems(activating: nil)
    try #require(folder.items.count == 2)
    let photo = try #require(folder.items.first)
    #expect(menuTitles(model.makePhotoMenu(for: photo.id, photo)).prefix(3) == [title, "Rating", "Add Keywords…"])
    model.showsRightPanel = true
    await model.readKeywords(of: model.itemsForKeywords)
    #expect(menuTitles(model.makePhotoMenu(for: photo.id, photo)).prefix(3) == [title, "Rating for 4 Photos", "Add Keywords to 4 Photos…"])

    let unsupported = try #require(model.folderContents).snapshot.itemIDs.suffix(2)
    model.selection = MediaSelection(Set(unsupported), activeID: unsupported[4])
    await model.readKeywords(of: model.itemsForKeywords)
    #expect(menuTitles(model.makePhotoMenu(for: unsupported[4], nil)) == ["Color Label for 2 Photos", "-", "Reveal in Finder"])
}

/// While another folder opens, a click selects nothing, and the panel stays about the selection.
@MainActor
@Test func theRightPanelSaysNothingAboutPhotosThatAreNotSelected() async throws {
    let folder = try await LargeFolder(names: ["1.xyz", "2.jpg", "3.jpg", "4.jpg", "5.jpg"])
    defer { folder.remove() }
    let model = folder.model
    let (unsupported, photo) = (try #require(folder.items.first), try #require(folder.items.last))
    try #require([unsupported, photo].map(\.displayName) == ["1.xyz", "2.jpg"])
    let selected = try #require(model.folderContents).snapshot.itemIDs.suffix(3)
    model.selection = MediaSelection(Set(selected), activeID: selected[2])
    model.showsRightPanel = true
    await model.readKeywords(of: model.itemsForKeywords)
    try #require(model.shownKeywords?.total == 3)
    model.selectedSource = .folder(folder.travel.id)
    try #require(model.isLeavingFolder)

    #expect(menuTitles(model.makePhotoMenu(for: unsupported.id, unsupported)) == ["Color Label", "-", "Reveal in Finder"])
    #expect(menuTitles(model.makePhotoMenu(for: photo.id, photo)) == ["Color Label", "Rating", "Select and Add Keywords…", "-", "Reveal in Finder"])
}

/// So many can't get a label, so nobody needs to know which ones they have.
@MainActor
@Test func theLabelsOfTooManyPhotosAreNotRead() async throws {
    let model = PreviewFixtures.makeModel()
    let probe = BrowserReadProbe(base: try #require(model.environment).catalogStore)
    model.environment?.getMediaItems = GetMediaItems(store: probe)
    let folder = try #require(model.folderContents?.folder)
    let ids = (1...Int64(AppModel.labelLimit + 1)).map { $0 }
    model.folderContents = OpenFolderContents(
        folder: folder, snapshot: try MediaIDSnapshot(folderID: folder.id, itemIDs: ids),
        loadedItems: LoadedMediaItems())
    model.selectAllItems(activating: nil)
    let menu = model.makePhotoMenu(for: 1, nil)
    #expect(menuTitles(menu).prefix(3) == ["Color Label for 100,001 Photos", "Rating", "Add Keywords…"])
    await (try photos(in: menu)).catalogRead?.value
    #expect(probe.labelReadsOnMainThread.isEmpty)
}

/// The Photo menu of the menu bar, which stays the same all the time. A test can't open it, so
/// this says what macOS says then.
@MainActor
private struct PhotoMenu {
    let menu: NSMenu
    private let bar = NSMenu()
    private let delegate = LibraryAppDelegate()

    init(_ model: AppModel) {
        menu = NSHostingMenu(rootView: PhotoMenuItems(model: model))
        delegate.model = model
        delegate.menuBar = { [bar] in bar }
    }

    func open(_ opened: NSMenu? = nil) async {
        NotificationCenter.default.post(name: NSMenu.didBeginTrackingNotification, object: opened ?? bar)
        // SwiftUI looks for changes only after this function has paused.
        await waitUntilMainThreadIsIdle()
    }

    func choose(_ label: String, in title: String) throws {
        menu.update()
        let submenu = try #require(menu.items.first { $0.title == title }?.submenu, "\(title)")
        submenu.update()
        let item = try #require(submenu.items.first { $0.title == label })
        #expect(NSApplication.shared.sendAction(try #require(item.action), to: item.target, from: item))
    }
}

@MainActor
@Test(arguments: [
    ([.red, .red, .red, .red, .red, .red], ["Red label"]),
    ([nil, nil, nil, nil, nil, nil], ["No label"]),
    ([.red, .red, .red, .red, .red, nil], []),
] as [([ChidoriDomain.Label?], [String])])
func theMenuBarChecksALabelOnlyIfAllSelectedPhotosHaveIt(
    labels: [ChidoriDomain.Label?], checked: [String]
) async throws {
    let (folder, probe) = try await selectAll(labels)
    defer { folder.remove() }
    let gate = ReadGate()
    defer { gate.release() }
    probe.blockLabelReads(with: gate)
    let photo = PhotoMenu(folder.model)
    // While it is closed, nobody asks the catalog, however often the selection changes.
    #expect(checkedItems(in: title, of: photo.menu) == [])
    await photo.open(NSMenu())
    #expect(probe.labelReadsOnMainThread.isEmpty, "another menu")

    await photo.open()
    #expect(checkedItems(in: title, of: photo.menu) == [], "the catalog hasn't answered")
    gate.release()
    await folder.model.openedMenu.inMenuBar?.catalogRead?.value
    await waitUntilMainThreadIsIdle()
    #expect(checkedItems(in: title, of: photo.menu) == checked)
    #expect(probe.labelReadsOnMainThread == [false])
}

@MainActor
@Test func theMenuBarIsAboutAllSelectedPhotosInLoupeView() async throws {
    let (folder, _) = try await selectAll([.red, .blue, .red, .red, .red, .red])
    defer { folder.remove() }
    let model = folder.model
    let photo = PhotoMenu(model)
    let blue = try #require(folder.items.last).id
    model.chooseItem(blue)
    model.openLoupe()
    try #require(model.loupe != nil)
    await photo.open()
    #expect(checkedItems(in: title, of: photo.menu) == [])
    model.selectItem(blue)
    await photo.open()
    #expect(checkedItems(in: "Color Label", of: photo.menu) == ["Blue label"])
}

/// What the menu said about the photos before is never said about others.
@MainActor
@Test func theMenuBarForgetsTheLabelsOfOtherPhotos() async throws {
    let (folder, _) = try await selectAll([.red, .blue, .red, .red, .red, .red])
    defer { folder.remove() }
    let model = folder.model
    let (red, blue) = (try #require(folder.items.first), try #require(folder.items.last))
    let photo = PhotoMenu(model)
    model.selectItem(red.id)
    await photo.open()
    #expect(checkedItems(in: "Color Label", of: photo.menu) == ["Red label"])
    model.selectItem(blue.id)
    await waitUntilMainThreadIsIdle()
    #expect(checkedItems(in: "Color Label", of: photo.menu) == [])
    await photo.open()
    #expect(checkedItems(in: "Color Label", of: photo.menu) == ["Blue label"])
}

/// As in the context menu: the title said how many photos get the label.
@MainActor
@Test func theMenuBarLabelsOnlyThePhotosItNamed() async throws {
    let (folder, _) = try await selectAll([nil, nil, nil, nil, nil, nil])
    defer { folder.remove() }
    let model = folder.model
    let photo = PhotoMenu(model)
    await photo.open()
    // Another photo is selected, and the menu can't know yet.
    photo.menu.update()
    model.selectItem(try #require(folder.items.first).id)
    try photo.choose("Red label", in: title)
    #expect(model.labelError == .itemsMoved)

    await photo.open()
    try photo.choose("Red label", in: "Color Label")
    await model.newestChange?.value
    #expect(folder.items.map(\.colorLabel) == [.red, nil])
    #expect(model.labelError == nil)
}
#endif
