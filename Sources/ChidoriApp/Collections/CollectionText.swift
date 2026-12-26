import Foundation
import ChidoriDomain

/// What the window and VoiceOver say about smart collections.
enum CollectionText {
    static let saveFilter = "Save Filter as Smart Collection…"
    static let couldNotRead = "Couldn't read your smart collections."
    static let folderMark = OutlineMark(symbolName: nil, text: "Collection folder")
    static let collectionMark = OutlineMark(symbolName: nil, text: "Smart collection")

    static func name(_ name: CollectionName?) -> String {
        name?.text ?? "Unreadable name"
    }

    /// - Parameter filter: From `FilterText.summary`.
    static func madeOf(folder: String, includesSubfolders: Bool, filter: String) -> String {
        "The photos in “\(folder)”\(includesSubfolders ? " and its subfolders" : "") that fit the filter: \(filter)."
    }

    static func saved(_ name: String) -> String { "Saved the smart collection “\(name)”" }
    static func deleted(_ name: String) -> String { "Deleted the smart collection “\(name)”" }

    static func question(_ name: String) -> String { "Delete the smart collection “\(name)”?" }
    static let questionDetails = "This deletes only its rules, and no photo. You can't undo it."

    static func nameTaken(by other: CollectionEntry) -> String {
        switch other {
        case .folder(let folder): "There is already a collection folder named “\(name(folder.name))”."
        case .collection(let collection): "There is already a smart collection named “\(name(collection.name))”."
        }
    }

    /// Why a new smart collection can't have this name at the top level, or nil if it can.
    ///
    /// - Parameter tree: Nil if it couldn't be read. Then the catalog decides when saving.
    static func problem(withName typed: String, in tree: CollectionTree?) -> String? {
        do {
            let name = try CollectionName(typed)
            try tree?.checkNew(name, inFolder: nil)
            return nil
        } catch CatalogError.collectionNameTaken(let other) {
            return nameTaken(by: other)
        } catch {
            return "Enter a name."
        }
    }
}

extension CollectionActionError {
    var userMessage: String {
        switch self {
        case .tooManyRules:
            "This filter has too many keywords for a smart collection, which can have \(RuleTree.maxRuleCount) rules."
        case .notSaved(let name, isSomethingGone: true):
            "The smart collection “\(name)” wasn't saved, because a keyword or the folder of the filter is gone."
        case .notSaved(let name, isSomethingGone: false):
            "Couldn't save the smart collection “\(name)”. Try again."
        case .nameTaken(let other):
            "The filter wasn't saved. \(CollectionText.nameTaken(by: other))"
        case .notDeleted(let name):
            "Couldn't delete the smart collection “\(name)”. Try again."
        case .inUse(let name, let users):
            "The smart collection “\(name)” wasn't deleted, because the rules of \(users.map { "“\($0)”" }.formatted(.list(type: .and))) name it."
        }
    }
}
