#if DEBUG
import GRDB
import Testing
import ChidoriDomain
import ChidoriServices
import TestSupport
@testable import ChidoriApp
@testable import ChidoriPersistence

/// A model for `OwnChangeInTheApp`. The IDs are known before a test damages the catalog.
@MainActor
struct ModelToChange {
    let model: AppModel
    let catalog: CatalogDatabase
    /// Keywords.
    let family: Int64
    let italy: Int64
    /// Two collection folders beside each other, and a smart collection in the first one.
    let trips: CollectionRowID
    let other: CollectionRowID
    let winter: CollectionRowID

    /// Two photos are selected. Each has the keyword "Family", and their red label is undone if
    /// `change` is redo. What opens or is chosen before the change is there already, such as the
    /// editor with what the user typed.
    init(for change: OwnChangeInTheApp, _ model: AppModel) async throws {
        self.model = model
        catalog = try #require(model.environment?.catalogStore as? CatalogDatabase)
        (family, italy) = (try model.keywordID("Family"), try model.keywordID("Italy"))
        model.seePhotos()
        model.expandsKeywordList = true
        await model.readKeywordTree()
        try model.select(["beach.jpg", "sunset.jpg"])
        await model.setSelectedItemLabel(nil)
        await model.setSelectedItemLabel(.red)
        let tripsID = try model.addCollectionFolder("Trips")
        (trips, other) = (.folder(tripsID), .folder(try model.addCollectionFolder("Other")))
        let winterID = try model.addCollection("Winter", in: tripsID)
        winter = .collection(winterID)
        await model.readCollections()
        switch change {
        case .redo: await model.takeBack(.undo).value
        case .saveFilter: await model.filter(labels: [.red])
        case .newCollection:
            await model.newSmartCollection()
            try typeInEditor()
        case .changeCollection:
            await model.editRules(of: try #require(model.collections.collection(winterID)))
            try typeInEditor()
        case .labelName: model.labelNaming.type("To print", for: .blue)
        default: break
        }
    }

    private func typeInEditor() throws {
        let editor = try #require(model.collections.editor)
        editor.name = "Videos"
        editor.setRule(DraftRule(.kind(.video)), of: editor.lines[1].id)
    }
}

/// Changes of the user's own work, as the window makes them.
enum OwnChangeInTheApp: String, CaseIterable, Sendable {
    case label, rating, addKeyword, removeKeyword, renameKeyword, moveKeyword, deleteKeyword, undo, redo, folderLabel
    /// Of smart collections. The editor saves the second and the third.
    case saveFilter, newCollection, changeCollection, duplicateCollection, moveCollection, renameCollection,
         deleteCollection
    case newCollectionFolder, moveCollectionFolder, renameCollectionFolder, deleteCollectionFolder
    /// The user's own name for a color label.
    case labelName

    /// The table that the change begins with.
    var table: String {
        switch self {
        case .label, .rating, .addKeyword, .removeKeyword, .undo, .redo: "media_items"
        case .renameKeyword, .moveKeyword, .deleteKeyword: "keywords"
        case .folderLabel: "folders"
        case .saveFilter, .newCollection, .changeCollection, .duplicateCollection, .moveCollection, .renameCollection,
             .deleteCollection:
            "smart_collections"
        case .newCollectionFolder, .moveCollectionFolder, .renameCollectionFolder, .deleteCollectionFolder:
            "collection_folders"
        case .labelName: "label_names"
        }
    }

    @MainActor
    func make(in scene: ModelToChange) async throws {
        let model = scene.model
        switch self {
        case .label: await model.setSelectedItemLabel(.blue)
        case .rating: await model.rate(.stars(.four))
        case .addKeyword: await model.addKeywords("Boats")
        case .removeKeyword: model.changeSelectedKeyword(.remove(scene.family))
        case .renameKeyword:
            if model.keywordList.renamedID == nil {
                model.startRenamingKeyword(scene.family)
            }
            model.keywordList.newName = "Friends"
            model.renameKeyword()
        case .moveKeyword: model.moveKeyword(scene.family, into: scene.italy)
        case .deleteKeyword:
            model.askToDeleteKeyword(scene.family)
            await model.newestChange?.value
            // Nil if the catalog couldn't be read for the question.
            if let deletion = model.keywordList.deletion {
                model.keywordList.deletion = nil
                model.deleteKeyword(deletion)
            }
        case .undo: model.takeBack(.undo)
        case .redo: model.takeBack(.redo)
        case .folderLabel: await model.setFolderLabel(.green, for: [try #require(model.folderContents?.folder).id])
        case .saveFilter:
            model.askToSaveFilter()
            model.saveFilter(try #require(model.collections.filterToSave), as: "Red")
        // Types nothing again after a failure.
        case .newCollection, .changeCollection: model.saveEditedCollection()
        case .duplicateCollection: try model.collectionMenu(for: [scene.winter]).choose(CollectionText.duplicate)
        case .moveCollection: model.move(scene.winter, to: nil)
        case .moveCollectionFolder: model.move(scene.trips, to: scene.other.folderID)
        case .renameCollection: try rename(scene.winter, in: model)
        case .renameCollectionFolder: try rename(scene.trips, in: model)
        case .newCollectionFolder:
            if model.collections.naming == nil { model.newCollectionFolder() }
            model.saveName(Self.typedName, for: try #require(model.collections.naming))
        case .deleteCollection:
            model.askToDelete(try #require(model.collections.entry(scene.winter)))
            let asked = try #require(model.collections.toDelete)
            model.collections.toDelete = nil
            model.delete(asked)
        case .deleteCollectionFolder:
            model.askToDelete(try #require(model.collections.entry(scene.trips)))
            let asked = try #require(model.collections.folderToDelete)
            model.collections.folderToDelete = nil
            model.delete(asked)
        // As Return does. Types nothing again after a failure.
        case .labelName: model.saveLabelName(.blue, isAgain: true)
        }
        await model.newestChange?.value
    }

    private static let typedName = "Asia"

    /// The sheet is still open after a failure.
    @MainActor
    private func rename(_ row: CollectionRowID, in model: AppModel) throws {
        if model.collections.naming == nil { model.askToRename(try #require(model.collections.entry(row))) }
        model.saveName(Self.typedName, for: try #require(model.collections.naming))
    }

    /// The message that the window shows after `make`.
    @MainActor
    func problem(in model: AppModel) -> String? {
        switch self {
        case .label: model.labelError?.userMessage
        case .rating: model.ratingError?.userMessage
        case .addKeyword, .removeKeyword, .moveKeyword, .deleteKeyword: model.keywordError?.userMessage
        case .renameKeyword: model.keywordList.renameProblem
        case .undo, .redo: model.undoReport.flatMap { $0.kind == .problem ? $0.text : nil }
        case .folderLabel: model.folderLabelError?.userMessage
        case .saveFilter, .duplicateCollection, .moveCollection, .deleteCollection, .moveCollectionFolder,
             .deleteCollectionFolder:
            model.collections.error?.userMessage
        case .newCollection, .changeCollection: model.collections.editor?.failure
        case .labelName: model.labelNaming.problem(with: .blue)
        case .renameCollection, .newCollectionFolder, .renameCollectionFolder:
            model.collections.naming?.failure(of: Self.typedName)
        }
    }
}

/// Everything that the user has added.
func ownWork(_ catalog: CatalogDatabase) throws -> [String] {
    try catalog.read { db in
        try OwnWork.queries.flatMap { try Row.fetchAll(db, sql: $0).map(\.description) }
    }
}
#endif
