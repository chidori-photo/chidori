// Scenarios: features/labeling/color-labels.feature, features/browsing/media-item-actions.feature
#if DEBUG
import AppKit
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
    model.environment?.catalogStore = probe
    await model.refreshLibrary()
    model.selectAllItems(activating: nil)
    try #require(folder.items.count < labels.count)
    return (folder, probe)
}

private let title = "Color Label for 6 Photos"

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
    probe.blockLabelReads(with: gate)
    let ids = folder.model.selection.itemIDs
    let photo = try #require(folder.items.first)
    let menu = folder.model.makePhotoMenu(for: photo.id, photo)
    // It is there although the catalog hasn't answered.
    await waitUntil { gate.didEnter }
    #expect(menuTitles(menu) == [title, "Add Keywords…", "-", "Reveal in Finder"])
    #expect(checkedItems(in: title, of: menu) == [])
    gate.release()
    await folder.model.menuLabelRead?.value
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
    #expect(checkedItems(in: title, of: folder.model.makePhotoMenu(for: photo.id, photo)) == [])
    folder.model.selectItem(photo.id)
    #expect(checkedItems(in: "Color Label", of: folder.model.makePhotoMenu(for: photo.id, photo)) == ["Red label"])
    await folder.model.menuLabelRead?.value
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
    #expect(menuTitles(model.makePhotoMenu(for: photo.id, photo)).prefix(2) == [title, "Add Keywords…"])
    model.showsRightPanel = true
    await model.readKeywords(of: model.itemsForKeywords)
    #expect(menuTitles(model.makePhotoMenu(for: photo.id, photo)).prefix(2) == [title, "Add Keywords to 4 Photos…"])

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
    model.selectedFolderID = folder.travel.id
    try #require(model.isLeavingFolder)

    #expect(menuTitles(model.makePhotoMenu(for: unsupported.id, unsupported)) == ["Color Label", "-", "Reveal in Finder"])
    #expect(menuTitles(model.makePhotoMenu(for: photo.id, photo)) == ["Color Label", "Select and Add Keywords…", "-", "Reveal in Finder"])
}

/// So many can't get a label, so nobody needs to know which ones they have.
@MainActor
@Test func theLabelsOfTooManyPhotosAreNotRead() async throws {
    let model = PreviewFixtures.makeModel()
    let probe = BrowserReadProbe(base: try #require(model.environment).catalogStore)
    model.environment?.catalogStore = probe
    let folder = try #require(model.folderContents).folder
    let ids = (1...Int64(AppModel.labelLimit + 1)).map { $0 }
    model.folderContents = OpenFolderContents(
        folder: folder, snapshot: try MediaIDSnapshot(folderID: folder.id, itemIDs: ids),
        loadedItems: LoadedMediaItems())
    model.selectAllItems(activating: nil)
    let menu = model.makePhotoMenu(for: 1, nil)
    #expect(menuTitles(menu).prefix(2) == ["Color Label for 100,001 Photos", "Add Keywords…"])
    await model.menuLabelRead?.value
    #expect(probe.labelReadsOnMainThread.isEmpty)
}
#endif
