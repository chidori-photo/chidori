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
    /// The heading of the hidden list, about the one that is open.
    static func openInside(_ name: String) -> SectionSummary {
        SectionSummary(text: name, spokenText: "\(name) is open", tooltip: name)
    }

    /// The same if none is.
    static func inside(count: Int) -> SectionSummary {
        let text = count == 1 ? "1 smart collection" : "\(count.formatted()) smart collections"
        return SectionSummary(text: count.formatted(), spokenText: text, tooltip: text)
    }

    static let noPhotoFits = "No photo fits the rules of this collection."
    /// In the subtitle, as the glossary asks for everything that spans folders.
    static let missesFolders = "Not everything is indexed"

    static func name(_ name: CollectionName?) -> String {
        name?.text ?? "Unreadable name"
    }

    /// Its name after those of the collection folders that it is in, from the top level on. As with
    /// folders on the NAS, slashes stand between them, also for VoiceOver.
    static func path(of collection: CollectionReference, in tree: CollectionTree?) -> String {
        path((tree?.path(ofFolder: collection.folderID) ?? []).map(\.name) + [collection.name])
    }

    /// The same for a collection folder.
    static func path(ofFolder folderID: Int64, in tree: CollectionTree?) -> String {
        path((tree?.path(ofFolder: folderID) ?? []).map(\.name))
    }

    private static func path(_ names: [CollectionName?]) -> String {
        names.map(name).joined(separator: "/")
    }

    /// - Parameter filter: From `FilterText.summary`.
    static func madeOf(folder: String, includesSubfolders: Bool, filter: String) -> String {
        "The photos in “\(folder)”\(includesSubfolders ? " and its subfolders" : "") that fit the filter: \(filter)."
    }

    static func saved(_ name: String) -> String { "Saved the smart collection “\(name)”" }
    static func deleted(_ name: String) -> String { "Deleted the smart collection “\(name)”" }

    static let new = "New Smart Collection…"
    static let newFolder = "New Collection Folder…"
    /// Of the button beside the heading.
    static let add = "New Smart Collection or Collection Folder"
    /// Its tooltip. The Library menu has the key.
    static let addHelp = "New Smart Collection (⌘N) or Collection Folder"
    static let topLevel = KeywordText.topLevel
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

    static let deleteFolder = "Delete Collection Folder…"
    static func folderCreated(_ name: String) -> String { "Made the collection folder “\(name)”" }
    static func folderDeleted(_ name: String) -> String { "Deleted the collection folder “\(name)”" }
    static let folderNotCreated = "Couldn't make the collection folder. Try again."
    static let rename = "Rename…"
    /// - Parameter isFolder: Whether it is about a collection folder.
    static func renameTitle(isFolder: Bool) -> String { isFolder ? "Rename Collection Folder" : "Rename Smart Collection" }
    static func renamed(_ name: String, to new: String) -> String { "Renamed “\(name)” to “\(new)”" }
    static let notRenamed = "Couldn't save the name. Try again."
    static let gone = "It was deleted."
    static let duplicate = "Duplicate"
    static func duplicated(_ name: String, as copy: String) -> String { "Duplicated “\(name)” as “\(copy)”" }
    static let moveTo = "Move to"
    static func moveTitle(isFolder: Bool) -> String {
        isFolder ? "Move Collection Folder to" : "Move Smart Collection to"
    }
    static let noOtherPlace = "Make a collection folder first."
    /// - Parameter path: From `path(ofFolder:in:)`, or nil for the top level.
    static func moved(_ name: String, into path: String?) -> String {
        KeywordText.moved(name, into: path, highlighted: nil)
    }

    /// Why it can't go there. Nil if trying again may help.
    static func whyNotMoved(_ error: any Error, to folderID: Int64?, in tree: CollectionTree?) -> String? {
        switch error {
        case CatalogError.collectionNameTaken(let other):
            nameTaken(by: other).dropLast()
                + (folderID.map { " in “\(path(ofFolder: $0, in: tree))”." } ?? " at the top level.")
        case CatalogError.collectionFolderInsideItself: "A collection folder can't go into itself or one inside it."
        case CatalogError.collectionFolderNotFound(folderID): placeGone
        case CatalogError.collectionFolderNotFound, CatalogError.smartCollectionNotFound: gone
        default: nil
        }
    }
    static let placeGone = "The collection folder that it should go into was deleted."

    static func newFolderNote(inFolder folderID: Int64?, in tree: CollectionTree?) -> String {
        "\(place(inFolder: folderID, in: tree)) It can hold smart collections and other collection folders."
    }

    /// Where something new will be: in this collection folder, or at the top level for nil, and if the
    /// folder is gone.
    static func place(inFolder folderID: Int64?, in tree: CollectionTree?) -> String {
        let path = folderID.map { path(ofFolder: $0, in: tree) } ?? ""
        return "It will be \(path.isEmpty ? "at the top level" : "in “\(path)”")."
    }

    static func folderQuestion(_ name: String) -> String { "Delete the collection folder “\(name)”?" }

    /// How much is deleted with the folder, and the button that does it.
    static func folderQuestionDetails(_ deletion: CollectionFolderDeletion) -> String {
        (deletion.isAskedAgain ? "Something in it has changed meanwhile. " : "")
            + "\(inFolder(deletion.contents)) No photo is deleted. You can't undo it."
    }

    private static func inFolder(_ contents: CollectionFolderContents) -> String {
        // The folder itself is among them.
        let folders = contents.folderIDs.count - 1
        let collections = contents.collectionIDs.count
        let parts = [
            folders == 0 ? nil : folders == 1 ? "1 collection folder" : "\(folders.formatted()) collection folders",
            collections == 0 ? nil
                : collections == 1 ? "1 smart collection" : "\(collections.formatted()) smart collections",
        ].compactMap(\.self)
        return parts.isEmpty ? "It is empty." : "This also deletes \(parts.joined(separator: " and ")) in it."
    }

    static func question(_ name: String) -> String { "Delete the smart collection “\(name)”?" }
    static let questionDetails = "This deletes only its rules, and no photo. You can't undo it."

    static func nameTaken(by other: CollectionEntry) -> String {
        switch other {
        case .folder(let folder): "There is already a collection folder named “\(name(folder.name))”."
        case .collection(let collection): "There is already a smart collection named “\(name(collection.name))”."
        }
    }

    /// Why a smart collection or a collection folder can't have this name, or nil if it can.
    ///
    /// - Parameters:
    ///   - entry: What has another name so far, or nil for something new.
    ///   - folderID: Where it is or goes, or nil for the top level.
    ///   - tree: Nil if it couldn't be read. Then the catalog decides when saving.
    static func problem(
        withName typed: String, of entry: CollectionEntry? = nil, inFolder folderID: Int64? = nil,
        in tree: CollectionTree?
    ) -> String? {
        do {
            let name = try CollectionName(typed)
            if let entry {
                try tree?.checkChange(of: entry, to: name, inFolder: folderID)
            } else {
                try tree?.checkNew(name, inFolder: folderID)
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
        case .placeGone(let name):
            "The smart collection “\(name)” wasn't saved. \(CollectionText.placeGone)"
        case .nameTaken(let other):
            "The filter wasn't saved. \(CollectionText.nameTaken(by: other))"
        case .notEditable(let name?, let problem?):
            "The rules of “\(name)” can't be edited, because \(problem.reason)."
        case .notEditable(let name?, nil):
            "Couldn't read the rules of “\(name)”. Try again."
        case .notEditable(nil, _):
            "Couldn't read your keywords for a new smart collection. Try again."
        case .notDuplicated(let name, let problem?):
            "The smart collection “\(name)” wasn't duplicated, because \(problem.reason)."
        case .notDuplicated(let name, nil):
            "Couldn't duplicate the smart collection “\(name)”. Try again."
        case .notMoved(let name, let reason):
            reason.map { "“\(name)” wasn't moved. \($0)" } ?? "Couldn't move “\(name)”. Try again."
        case .notDeleted(let name):
            "Couldn't delete the smart collection “\(name)”. Try again."
        case .inUse(let name, let users):
            "The smart collection “\(name)” wasn't deleted, because the rules of \(users.map { "“\($0)”" }.formatted(.list(type: .and))) name it."
        case .folderNotDeleted(let name):
            "Couldn't delete the collection folder “\(name)”. Try again."
        case .folderInUse(let name, let users):
            "The collection folder “\(name)” wasn't deleted, because the rules of \(users.map { "“\($0)”" }.formatted(.list(type: .and))) name a smart collection in it."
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
    /// The rest of a sentence that names the smart collection, after "because".
    var reason: String {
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
