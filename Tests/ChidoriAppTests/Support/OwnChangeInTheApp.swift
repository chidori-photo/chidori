#if DEBUG
import GRDB
import Testing
import ChidoriDomain
import ChidoriServices
import TestSupport
@testable import ChidoriApp
@testable import ChidoriPersistence

/// Changes of the user's own work, as the window makes them, with the two photos of
/// `makeModelToChange`.
enum OwnChangeInTheApp: String, CaseIterable, Sendable {
    case label, rating, addKeyword, removeKeyword, renameKeyword, moveKeyword, deleteKeyword, undo, redo, folderLabel

    @MainActor
    func make(in model: AppModel) async throws {
        switch self {
        case .label: await model.setSelectedItemLabel(.blue)
        case .rating: await model.rate(.stars(.four))
        case .addKeyword: await model.addKeywords("Boats")
        case .removeKeyword: model.changeSelectedKeyword(.remove(try model.keywordID("Family")))
        case .renameKeyword:
            if model.keywordList.renamedID == nil {
                model.startRenamingKeyword(try model.keywordID("Family"))
            }
            model.keywordList.newName = "Friends"
            model.renameKeyword()
        case .moveKeyword: model.moveKeyword(try model.keywordID("Family"), into: try model.keywordID("Italy"))
        case .deleteKeyword:
            model.askToDeleteKeyword(try model.keywordID("Family"))
            await model.newestChange?.value
            let deletion = try #require(model.keywordList.deletion)
            model.keywordList.deletion = nil
            model.deleteKeyword(deletion)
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

/// Two photos are selected. Each has the keyword "Family", and their red label is undone if
/// `change` is redo.
@MainActor
func makeModelToChange(for change: OwnChangeInTheApp) async throws -> (AppModel, CatalogDatabase) {
    let (model, _) = try makeKeywordModel()
    model.seePhotos()
    model.expandsKeywordList = true
    await model.readKeywordTree()
    try model.select(["beach.jpg", "sunset.jpg"])
    await model.setSelectedItemLabel(nil)
    await model.setSelectedItemLabel(.red)
    if change == .redo { await model.takeBack(.undo).value }
    return (model, try #require(model.environment?.catalogStore as? CatalogDatabase))
}

/// Everything that the user has added to photos and folders.
func ownWork(_ catalog: CatalogDatabase) throws -> [String] {
    try catalog.read { db in
        try OwnWork.queries.flatMap { try Row.fetchAll(db, sql: $0).map(\.description) }
    }
}
#endif
