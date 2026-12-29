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
    let family: Int64
    let italy: Int64

    /// Two photos are selected. Each has the keyword "Family", and their red label is undone if
    /// `change` is redo.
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
        if change == .redo { await model.takeBack(.undo).value }
    }
}

/// Changes of the user's own work, as the window makes them.
enum OwnChangeInTheApp: String, CaseIterable, Sendable {
    case label, rating, addKeyword, removeKeyword, renameKeyword, moveKeyword, deleteKeyword, undo, redo, folderLabel

    /// The table that the change begins with.
    var table: String {
        switch self {
        case .label, .rating, .addKeyword, .removeKeyword, .undo, .redo: "media_items"
        case .renameKeyword, .moveKeyword, .deleteKeyword: "keywords"
        case .folderLabel: "folders"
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
        }
        await model.newestChange?.value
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
        }
    }
}

/// Everything that the user has added to photos and folders.
func ownWork(_ catalog: CatalogDatabase) throws -> [String] {
    try catalog.read { db in
        try OwnWork.queries.flatMap { try Row.fetchAll(db, sql: $0).map(\.description) }
    }
}
#endif
