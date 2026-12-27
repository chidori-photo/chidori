import Foundation
import Observation
import ChidoriDomain

/// A row in the sidebar's list of collections. A collection folder and a smart collection can
/// have the same ID.
enum CollectionRowID: Hashable, Sendable {
    case folder(Int64)
    case collection(Int64)
}

/// What the sidebar shows of the smart collections and their folders, and what the user is
/// asked about them.
///
/// A class of its own keeps these properties together, because an extension of `AppModel`
/// can't store any.
@MainActor
@Observable
final class CollectionListState {
    /// All of them as they were read last, or nil before that.
    var tree: CollectionTree? {
        didSet {
            updateNodes()
            if case .collection(let id) = highlighted, collection(id) == nil {
                highlighted = nil
            }
        }
    }
    /// The same as rows, kept as built.
    private(set) var nodes: [OutlineNodeSnapshot<CollectionRowID>] = []
    var couldNotRead = false
    /// The number of the newest read, so that an older one that ends later changes nothing.
    @ObservationIgnored var lastRead = 0
    /// The row that the user clicked or went to with the arrow keys. A smart collection opens
    /// then, but one that was just saved, or a collection folder, is only highlighted.
    var highlighted: CollectionRowID?
    /// The smart collection that is open or about to (`AppModel.selectedSource`).
    var requested: Int64? {
        didSet {
            if requested != oldValue { updateNodes() }
        }
    }
    /// Those that couldn't be opened the last time.
    var unopenable: Set<Int64> = [] {
        didSet {
            if unopenable != oldValue { updateNodes() }
        }
    }
    /// The folder that was open before the smart collection, or that the user had asked for if it
    /// couldn't be read. It opens again if that one is deleted.
    @ObservationIgnored var folderBefore: Int64?
    /// The filter whose name is being asked for.
    var filterToSave: FilterToSave?
    /// The sheet for a new smart collection or the rules of an old one.
    var editor: CollectionEditor?
    /// The smart collection whose rules this version can't read. The user is asked whether to
    /// replace them.
    var toReplaceRules: CollectionReference?
    /// The sheet that asks for the name of a collection folder.
    var naming: CollectionNaming?
    /// The collection folder that the user is asked about before it is deleted.
    var folderToDelete: CollectionFolderDeletion?
    /// The smart collection that the user is asked about before it is deleted.
    var toDelete: CollectionReference?
    /// Whether a sheet or a question about smart collections is open. Only one can be at a time,
    /// whatever it is about.
    var isAsking: Bool {
        editor != nil || filterToSave != nil || toReplaceRules != nil || toDelete != nil
    }
    var error: CollectionActionError?
    /// Whether the photos of the open one still fit.
    let comparison = CollectionComparison()

    /// Whether the sidebar has them. Not before they were read, or it would say for a moment
    /// that there are none.
    var isShown: Bool { tree != nil || couldNotRead }

    /// The smart collection that the Library menu is about.
    var highlightedCollection: CollectionReference? {
        if case .collection(let id) = highlighted { collection(id) } else { nil }
    }

    /// The one that is highlighted, or nil if that is a smart collection.
    var highlightedFolder: CollectionFolder? { nil }

    /// The row that the list was asked to show last.
    var revealed: OutlineReveal<CollectionRowID>? { nil }

    /// Highlights a row after a change. It doesn't bring it into view yet.
    func show(_ row: CollectionRowID) { highlighted = row }

    /// Whether the keys go to the list. Not known yet.
    var hasKeyboard: Bool { false }

    /// What a row stands for, or nil if that is gone.
    func entry(_ row: CollectionRowID) -> CollectionEntry? { nil }

    /// Where a smart collection can be.
    var places: [CollectionPlace] { [] }

    /// After something else couldn't be opened.
    func highlightOpenOne() {
        highlighted = requested.map(CollectionRowID.collection)
    }

    func collection(_ id: Int64) -> CollectionReference? {
        tree?.collections.first { $0.id == id }
    }

    func name(of id: Int64) -> String { CollectionText.name(collection(id)?.name) }

    /// Its name after those of the collection folders that it is in, from the top level on.
    func path(of collection: CollectionReference) -> String {
        CollectionText.path(of: collection, in: tree)
    }

    /// Folders first, and both in the order that Finder would sort them. There are at most
    /// hundreds.
    private func updateNodes() {
        func sorted(_ rows: [OutlineFlatRow<CollectionRowID>]) -> [OutlineFlatRow<CollectionRowID>] {
            rows.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        }
        let folders = (tree?.folders ?? []).map { folder in
            OutlineFlatRow(
                id: CollectionRowID.folder(folder.id), parentID: folder.parentID.map(CollectionRowID.folder),
                symbolName: "archivebox", title: CollectionText.name(folder.name),
                mark: CollectionText.folderMark, detail: nil)
        }
        let collections = (tree?.collections ?? []).map { collection in
            let isOpen = collection.id == requested
            return OutlineFlatRow(
                id: CollectionRowID.collection(collection.id),
                parentID: collection.folderID.map(CollectionRowID.folder),
                symbolName: isOpen ? "gearshape.fill" : "gearshape", title: CollectionText.name(collection.name),
                mark: isOpen ? CollectionText.openMark
                    : unopenable.contains(collection.id) ? CollectionText.unopenableMark
                    : CollectionText.collectionMark,
                detail: nil)
        }
        nodes = OutlineNodeSnapshot.makeTree(from: sorted(folders) + sorted(collections), reusing: nodes)
    }
}

/// A filter that is about to become a smart collection, as it was when the user asked for that.
/// `Identifiable` lets a sheet show it.
struct FilterToSave: Identifiable {
    let rules: RuleTree
    /// What it is made of, in words.
    let text: String
    /// The collection folder that it goes into, or nil for the top level.
    let folderID: Int64?

    var id: RuleTree { rules }
}

/// A place for a smart collection or a collection folder.
struct CollectionPlace: Equatable {
    /// Nil for the top level.
    let folderID: Int64?
    /// As in `Trips/Europe`.
    let path: String
}

/// A collection folder to delete, and what that deletes.
struct CollectionFolderDeletion: Equatable {
    let folder: CollectionFolder
    let contents: CollectionFolderContents
}

/// Why something couldn't be done with a smart collection.
enum CollectionActionError: Error, Equatable {
    case tooManyRules
    case notSaved(name: String, isSomethingGone: Bool)
    /// The window didn't know this one yet, or couldn't read the list.
    case nameTaken(by: CollectionEntry)
    /// Its rules couldn't be read. Without a name, a new one couldn't be started.
    case notEditable(name: String?, CollectionProblem?)
    case notDeleted(name: String)
    /// Others use it, whose names these are.
    case inUse(name: String, by: [String])
    case notOpened(name: String, CollectionProblem)
    /// Trying again may help.
    case couldNotBeOpened(name: String, id: Int64)
    /// It is open, but couldn't be shown in another order.
    case notReordered(name: String, CollectionProblem)
    /// It is open, but what fits its rules now can't be found.
    case notUpdated(name: String, CollectionProblem)
    /// Trying again may help with these two.
    case couldNotUpdate(name: String)
    case couldNotCompare(name: String)
}

/// What is wrong with a smart collection, so that its photos can't be found.
enum CollectionProblem: Equatable {
    /// The names in here are those of another smart collection that it uses, or nil if it is about
    /// the one itself.
    case targetsDeleted([RuleTarget], of: String?)
    case unreadable(String?)
    case tooLarge
    case gone

    /// Nil if the error is about something else, such as a catalog that can't be read.
    init?(_ error: any Error, of id: Int64) {
        func other(_ collection: CollectionReference) -> String? {
            collection.id == id ? nil : CollectionText.name(collection.name)
        }
        switch error {
        case CatalogError.deletedTargets(let targets, let collection):
            self = .targetsDeleted(targets, of: other(collection))
        case CatalogError.unreadableSmartCollection(let collection): self = .unreadable(other(collection))
        case CatalogError.smartCollectionTooLarge: self = .tooLarge
        case CatalogError.smartCollectionNotFound: self = .gone
        default: return nil
        }
    }
}
