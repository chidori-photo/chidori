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
            nodes = Self.nodes(of: tree, reusing: nodes)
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
    /// The row that the user clicked or went to with the arrow keys. It opens nothing yet.
    var highlighted: CollectionRowID?
    /// The filter whose name is being asked for.
    var filterToSave: FilterToSave?
    /// The smart collection that the user is asked about before it is deleted.
    var toDelete: CollectionReference?
    var error: CollectionActionError?

    /// Without any, the sidebar has only the folder tree.
    var isShown: Bool { !nodes.isEmpty || couldNotRead }

    /// The smart collection that the Library menu is about.
    var highlightedCollection: CollectionReference? {
        if case .collection(let id) = highlighted { collection(id) } else { nil }
    }

    func collection(_ id: Int64) -> CollectionReference? {
        tree?.collections.first { $0.id == id }
    }

    /// Folders first, and both in the order that Finder would sort them.
    private static func nodes(
        of tree: CollectionTree?, reusing previous: [OutlineNodeSnapshot<CollectionRowID>]
    ) -> [OutlineNodeSnapshot<CollectionRowID>] {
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
            OutlineFlatRow(
                id: CollectionRowID.collection(collection.id),
                parentID: collection.folderID.map(CollectionRowID.folder),
                symbolName: "gearshape", title: CollectionText.name(collection.name),
                mark: CollectionText.collectionMark, detail: nil)
        }
        return OutlineNodeSnapshot.makeTree(from: sorted(folders) + sorted(collections), reusing: previous)
    }
}

/// A filter that is about to become a smart collection, as it was when the user asked for that.
/// `Identifiable` lets a sheet show it.
struct FilterToSave: Identifiable {
    let rules: RuleTree
    /// What it is made of, in words.
    let text: String

    var id: RuleTree { rules }
}

/// Why something couldn't be done with a smart collection.
enum CollectionActionError: Error, Equatable {
    case tooManyRules
    case notSaved(name: String, isSomethingGone: Bool)
    /// The window didn't know this one yet, or couldn't read the list.
    case nameTaken(by: CollectionEntry)
    case notDeleted(name: String)
    /// Others use it, whose names these are.
    case inUse(name: String, by: [String])
}
