// Scenarios: features/collections/undo-collections.feature (@ui)
#if DEBUG
import AppKit
import SwiftUI
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

/// Trips(Italy, Europe(Alps)) and Printed, which Alps uses.
@MainActor
private struct Collections {
    let browser: ShuffledBrowser
    let trips, europe, italy, alps, printed: Int64

    var model: AppModel { browser.model }

    init() async throws {
        browser = try await ShuffledBrowser(order: .filename)
        let writer = try browser.writer
        trips = try writer.createCollectionFolder(named: CollectionName("Trips"), inFolder: nil).id
        europe = try writer.createCollectionFolder(named: CollectionName("Europe"), inFolder: trips).id
        italy = try await browser.create("Italy", .label(.red), in: trips)
        printed = try await browser.create("Printed", .kind(.photo))
        alps = try await browser.create("Alps", .not(.collection(printed)), in: europe)
    }

    func collection(_ id: Int64) throws -> CollectionReference { try #require(model.collections.collection(id)) }
    func folder(_ id: Int64) throws -> CollectionFolder { try #require(try model.collections.tree?.folder(id: id)) }

    /// Everything that the catalog has about them.
    func saved() throws -> Saved {
        let service = try #require(model.environment?.smartCollections)
        let tree = try service.tree()
        return Saved(tree: tree, rules: try tree.collections.map { try service.collection($0.id) })
    }

    struct Saved: Equatable {
        let tree: CollectionTree
        let rules: [SmartCollection]
    }
}

/// What the user can do with smart collections and their folders, with the name in the Edit menu.
private enum Change: String, CaseIterable {
    case new = "New Smart Collection"
    case duplicate = "Duplicate Smart Collection"
    case rename = "Rename Smart Collection"
    case move = "Move Smart Collection"
    case edit = "Edit Smart Collection"
    case delete = "Delete Smart Collection"
    case newFolder = "New Collection Folder"
    case renameFolder = "Rename Collection Folder"
    case moveFolder = "Move Collection Folder"
    case deleteFolder = "Delete Collection Folder"

    @MainActor
    func make(in collections: Collections) async throws {
        let model = collections.model
        switch self {
        case .new:
            model.saveFilter(
                FilterToSave(rules: try RuleTree(.label(.blue)), text: "", folderID: collections.europe), as: "Blue")
        case .duplicate: model.duplicate(try collections.collection(collections.italy))
        case .rename: try rename(.collection(collections.collection(collections.italy)), in: model)
        case .move: model.move(.collection(collections.italy), to: nil)
        case .edit:
            await model.editRules(of: try collections.collection(collections.italy))
            let editor = try #require(model.collections.editor)
            editor.name = "Rome"
            editor.setGroupKind(.none, of: editor.lines[0].id)
            model.saveEditedCollection()
        case .delete: model.delete(try collections.collection(collections.italy))
        case .newFolder:
            model.newCollectionFolder(at: .collection(collections.italy))
            model.saveName("Asia", for: try #require(model.collections.naming))
        case .renameFolder: try rename(.folder(collections.folder(collections.trips)), in: model)
        case .moveFolder: model.move(.folder(collections.europe), to: nil)
        case .deleteFolder:
            model.askToDelete(try collections.folder(collections.trips))
            model.delete(try #require(model.collections.folderToDelete))
        }
        await model.newestChange?.value
    }

    @MainActor
    private func rename(_ entry: CollectionEntry, in model: AppModel) throws {
        model.askToRename(entry)
        model.saveName("Journeys", for: try #require(model.collections.naming))
    }
}

/// ⌘Z used to take back the label of the photo instead.
@MainActor
@Test(arguments: Change.allCases)
private func undoTakesBackTheChangeAndNotTheOneToPhotos(change: Change) async throws {
    let collections = try await Collections()
    defer { collections.browser.remove() }
    let model = collections.model
    let photo = collections.browser.shown[0]
    model.selectItem(photo)
    await model.setSelectedItemLabel(.red)
    let before = try collections.saved()

    try await change.make(in: collections)
    let after = try collections.saved()
    try #require(after != before)
    #expect(model.undoMenu == UndoMenu(undo: change.rawValue, redo: nil))

    await model.takeBack(.undo).value
    #expect(try collections.saved() == before)
    #expect(model.collections.tree == before.tree, "the sidebar shows it at once")
    #expect(try collections.browser.item(photo).colorLabel == .red)
    #expect(model.undoMenu == UndoMenu(undo: "Set Red Label", redo: change.rawValue))

    await model.takeBack(.redo).value
    #expect(try collections.saved() == after)
    #expect(model.collections.tree == after.tree)
    #expect(model.undoMenu == UndoMenu(undo: change.rawValue, redo: nil))
}
#endif
