import Foundation
import ChidoriDomain

/// What the window and VoiceOver say about smart collections.
enum CollectionText {
    static let saveFilter = "Save Filter as Smart Collection…"
    static let couldNotRead = "Couldn't read your smart collections."
    static let folderMark = OutlineMark(symbolName: nil, text: "Collection folder")
    static let collectionMark = OutlineMark(symbolName: nil, text: "Smart collection")
    static let openMark = OutlineMark(symbolName: nil, text: "Smart collection, open")
    static let unopenableMark = OutlineMark(
        symbolName: "exclamationmark.triangle", text: "Smart collection, couldn't be opened", isProblem: true)
    static let noPhotoFits = "No photo fits the rules of this collection."
    /// In the subtitle, as the glossary asks for everything that spans folders.
    static let missesFolders = "Not everything is indexed"

    static func name(_ name: CollectionName?) -> String {
        name?.text ?? "Unreadable name"
    }

    /// Its name after those of the collection folders that it is in, from the top level on. As with
    /// folders on the NAS, slashes stand between them, also for VoiceOver.
    static func path(of collection: CollectionReference, in tree: CollectionTree?) -> String {
        var names = [name(collection.name)]
        var parentID = collection.folderID
        // The tree has no loops.
        while let folder = tree?.folders.first(where: { $0.id == parentID }) {
            names.insert(name(folder.name), at: 0)
            parentID = folder.parentID
        }
        return names.joined(separator: "/")
    }

    /// - Parameter filter: From `FilterText.summary`.
    static func madeOf(folder: String, includesSubfolders: Bool, filter: String) -> String {
        "The photos in “\(folder)”\(includesSubfolders ? " and its subfolders" : "") that fit the filter: \(filter)."
    }

    static func saved(_ name: String) -> String { "Saved the smart collection “\(name)”" }
    static func deleted(_ name: String) -> String { "Deleted the smart collection “\(name)”" }

    static let new = "New Smart Collection…"
    static let editRules = "Edit Rules…"
    static let none = "No collections yet."
    static let enterName = "Enter a name."
    static let changeName = "Choose another name."

    static func replaceQuestion(_ name: String) -> String { "Replace the rules of “\(name)”?" }
    static let replaceDetails =
        "This version of chidori can't read them. They stay until you save new ones, which you can't undo."

    static let update = "Update Collection"

    /// Beside the button.
    static func state(_ fit: CollectionFit) -> String {
        switch fit {
        case .allFit: "All photos fit the rules, and no others do."
        case .differs(let changes): self.changes(changes)
        case .notCompared: "Finding out which photos fit the rules."
        case .unknown: "Couldn't find out which photos fit the rules."
        }
    }

    /// What Update would change.
    static func changes(_ changes: CollectionChanges) -> String {
        let (leaving, arriving) = (changes.leavingCount, changes.arrivingCount)
        let gone = leaving == 1 ? "1 photo no longer fits" : "\(leaving.formatted()) photos no longer fit"
        guard arriving > 0 else {
            return gone
        }
        guard leaving > 0 else {
            return arriving == 1 ? "1 new photo fits" : "\(arriving.formatted()) new photos fit"
        }
        return "\(gone), \(arriving == 1 ? "1 new one does" : "\(arriving.formatted()) new ones do")"
    }

    /// What VoiceOver says once they are there.
    static func updated(count: Int) -> String {
        "Updated the collection, \(FilterText.photos(count))"
    }

    /// How much is deleted with the folder.
    static func folderQuestionDetails(_ deletion: CollectionFolderDeletion) -> String { "" }

    static func question(_ name: String) -> String { "Delete the smart collection “\(name)”?" }
    static let questionDetails = "This deletes only its rules, and no photo. You can't undo it."

    static func nameTaken(by other: CollectionEntry) -> String {
        switch other {
        case .folder(let folder): "There is already a collection folder named “\(name(folder.name))”."
        case .collection(let collection): "There is already a smart collection named “\(name(collection.name))”."
        }
    }

    /// Why a smart collection can't have this name, or nil if it can.
    ///
    /// - Parameters:
    ///   - collection: Nil for a new one at the top level.
    ///   - tree: Nil if it couldn't be read. Then the catalog decides when saving.
    static func problem(
        withName typed: String, of collection: CollectionReference? = nil, in tree: CollectionTree?
    ) -> String? {
        do {
            let name = try CollectionName(typed)
            if let collection {
                try tree?.checkRename(of: .collection(collection), to: name)
            } else {
                try tree?.checkNew(name, inFolder: nil)
            }
            return nil
        } catch CatalogError.collectionNameTaken(let other) {
            return nameTaken(by: other)
        } catch CatalogError.invalidCollectionName {
            return enterName
        } catch {
            // It was deleted meanwhile, which saving finds out.
            return nil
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
        case .notEditable(let name?, let problem?):
            "The rules of “\(name)” can't be edited, because \(problem.reason)."
        case .notEditable(let name?, nil):
            "Couldn't read the rules of “\(name)”. Try again."
        case .notEditable(nil, _):
            "Couldn't read your keywords for a new smart collection. Try again."
        case .notDeleted(let name):
            "Couldn't delete the smart collection “\(name)”. Try again."
        case .inUse(let name, let users):
            "The smart collection “\(name)” wasn't deleted, because the rules of \(users.map { "“\($0)”" }.formatted(.list(type: .and))) name it."
        case .notOpened(let name, let problem):
            "The smart collection “\(name)” wasn't opened, because \(problem.reason)."
        case .couldNotBeOpened(let name, _):
            "Couldn't open the smart collection “\(name)”. Try again."
        case .notReordered(let name, let problem):
            "The photos of “\(name)” stay in their order, because \(problem.reason)."
        case .notUpdated(let name, let problem):
            "The photos of “\(name)” stay as they are, because \(problem.reason)."
        case .couldNotUpdate(let name):
            "Couldn't update the smart collection “\(name)”. Try again."
        case .couldNotCompare(let name):
            "Couldn't find out whether the photos of “\(name)” still fit its rules."
        }
    }
}

extension CollectionProblem {
    /// The rest of a sentence that names the smart collection.
    fileprivate var reason: String {
        switch self {
        case .targetsDeleted(let targets, let other):
            (other.map { "the rules of “\($0)”, which it uses," } ?? "its rules")
                + " name \(Self.deleted(targets))"
        case .unreadable(let other):
            "this version of chidori can't read "
                + (other.map { "the rules of “\($0)”, which it uses" } ?? "its name or rules")
        case .tooLarge: "it uses too many other smart collections"
        case .gone: "it is no longer in the catalog"
        }
    }

    private static func deleted(_ targets: [RuleTarget]) -> String {
        let keywords = targets.count { if case .keyword = $0 { true } else { false } }
        let folders = targets.count { if case .folder = $0 { true } else { false } }
        return switch (keywords, folders) {
        case (1, 0): "a deleted keyword"
        case (_, 0): "deleted keywords"
        case (0, 1): "a deleted folder"
        case (0, _): "deleted folders"
        default: "deleted keywords and folders"
        }
    }
}
