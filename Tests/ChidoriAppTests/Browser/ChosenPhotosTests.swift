// Scenarios: features/labeling/color-labels.feature, features/collections/open-a-smart-collection.feature
import Foundation
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

private enum View: CaseIterable {
    case folder, folderWithSubfolders, smartCollection
}

/// Does random things to an open folder or smart collection, and keeps track of which photo each
/// selected item stood for when it was selected.
///
/// The size of a file is the number of its photo, and each has another one. A photo that takes the
/// place of another one is always moved too, under a new name. A file that only changes in its
/// place counts as the same photo, edited, once the window shows it.
@MainActor
private struct RandomUser {
    let browser: ShuffledBrowser
    var random: SplitMix64
    /// The photo that the user chose, by its item.
    private var chosen: [Int64: Int64] = [:]
    private var newest: Int64 = 1_000
    private(set) var labeled = 0
    private(set) var refused = 0

    private var model: AppModel { browser.model }
    private var folders: [Folder] { [browser.trip, browser.day, browser.other] }

    init(_ view: View, seed: UInt64) async throws {
        random = SplitMix64(seed: seed)
        browser = try await ShuffledBrowser(order: .filename, showsSubfolders: view == .folderWithSubfolders)
        for id in try allIDs() {
            newest += 1
            let item = try browser.item(id)
            let folder = try #require(folders.first { $0.id == item.folderID })
            try browser.save(newest, as: item.displayName, in: folder)
        }
        await model.refreshLibrary()
        // What was loaded before is still about the files from before.
        await load(browser.shown.filter { model.folderContents?.loadedItems[$0] != nil })
        if view == .smartCollection {
            let writer = try #require(browser.store.base as? any CatalogWriter)
            let id = try writer.createSmartCollection(
                named: CollectionName("Photos"), rules: RuleTree(.kind(.photo)), inFolder: nil).id
            await model.readCollections()
            await model.openCollection(id)
            try #require(model.openName == "Photos" && browser.shown.count == 23)
        }
    }

    private func allIDs() throws -> [Int64] { try folders.flatMap { try browser.ids(in: $0) } }

    private func photo(_ id: Int64) throws -> Int64 { try browser.item(id).fileSize }

    private mutating func any(_ ids: [Int64]) throws -> Int64 { try #require(ids.randomElement(using: &random)) }

    mutating func act() async throws {
        switch Int.random(in: 0..<12, using: &random) {
        case 0...2: try await select()
        case 3...4: try match()
        case 5: try move()
        case 6...7: await scroll()
        case 8: await model.refreshLibrary()
        default: try await label()
        }
        // What the app deselects by itself can only be too much.
        chosen = chosen.filter { model.selection.contains($0.key) }
    }

    private mutating func select() async throws {
        guard !browser.shown.isEmpty else { return }
        let id = try any(browser.shown)
        switch Int.random(in: 0..<4, using: &random) {
        case 0: model.selectAllItems(activating: nil)
        case 1: model.selectItem(id)
        case 2: model.extendSelection(to: id)
        default: model.toggleItem(id)
        }
        let selected = model.selection.itemIDs
        chosen = chosen.filter { selected.contains($0.key) }
        for id in selected where chosen[id] == nil {
            // The user sees what the window has loaded, even if the catalog knows more.
            chosen[id] = try model.folderContents?.loadedItems[id]?.fileSize ?? photo(id)
        }
        // Once what wasn't loaded has been read.
        _ = await model.photosToKeyword.items()
    }

    /// Another photo takes the place of an item and is then found in another folder.
    private mutating func match() throws {
        let id = try any(allIDs())
        let item = try browser.item(id)
        newest += 1
        let place = try #require(folders.first { $0.id == item.folderID })
        try browser.save(newest, as: item.displayName, in: place)
        let other = try #require(folders.filter { $0.id != place.id }.randomElement(using: &random))
        try browser.prepareMatch(of: id, showing: newest, as: "\(newest).jpg", in: other).match()
        try #require(try photo(id) == newest)
    }

    /// The same photo is found in another folder.
    private mutating func move() throws {
        let id = try any(allIDs())
        let item = try browser.item(id)
        let other = try #require(folders.filter { $0.id != item.folderID }.randomElement(using: &random))
        newest += 1
        try browser.prepareMatch(of: id, showing: item.fileSize, as: "\(newest).jpg", in: other).match()
        try #require(try browser.item(id).folderID == other.id)
    }

    private mutating func scroll() async {
        await load(Array(browser.shown.shuffled(using: &random).prefix(6)))
    }

    private func load(_ ids: [Int64]) async {
        let model = model
        model.loadItemsIfNeeded(ids: ids)
        await waitUntil { model.queuedItemLoadIDs.isEmpty && model.pendingItemLoads.isEmpty }
    }

    private mutating func label() async throws {
        guard !model.selection.isEmpty else { return }
        let wanted = Set(chosen.values)
        await model.setSelectedItemLabel(.green)
        let items = try allIDs().map { try browser.item($0) }.filter { $0.colorLabel != nil }
        let got = Set(items.map(\.fileSize))
        #expect(got.isSubset(of: wanted), "a photo that nobody chose has the label")
        if model.labelError == nil {
            #expect(got == wanted)
            labeled += 1
        } else {
            #expect(got.isEmpty)
            refused += 1
        }
        let writer = try #require(browser.store.base as? any CatalogWriter)
        _ = try writer.setMediaItemColorLabels(items, label: nil)
    }
}

@MainActor
@Test(arguments: View.allCases, [1, 2, 3, 12] as [UInt64])
private func noPhotoEverGetsALabelThatIDidNotGiveIt(view: View, seed: UInt64) async throws {
    var user = try await RandomUser(view, seed: seed)
    defer { user.browser.remove() }
    for _ in 0..<300 { try await user.act() }
    // Otherwise it would prove nothing.
    #expect(user.labeled >= 5 && user.refused >= 5, "\(user.labeled), \(user.refused)")
}
