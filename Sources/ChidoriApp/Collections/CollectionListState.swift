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
            if case .collection(let id) = highlighted, collection(id) == nil {
                highlighted = nil
            }
        }
    }
    /// The same as rows, kept as built.
    private(set) var nodes: [OutlineNodeSnapshot<CollectionRowID>] = []
    var couldNotRead = false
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
    case notDeleted(name: String)
    /// Others use it, whose names these are.
    case inUse(name: String, by: [String])
}
