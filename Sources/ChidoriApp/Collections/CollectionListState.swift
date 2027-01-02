import Foundation
import Observation
import ChidoriDomain

/// A row in the sidebar's list of collections. A collection folder and a smart collection can
/// have the same ID. The settings have the names of these cases (`OutlineMemory`).
enum CollectionRowID: Hashable, Codable, Sendable {
    case folder(Int64)
    case collection(Int64)

    /// The ID of a collection folder, or nil for a smart collection.
    var folderID: Int64? { if case .folder(let id) = self { id } else { nil } }
}

extension CollectionEntry {
    var row: CollectionRowID {
        switch self {
        case .folder(let folder): .folder(folder.id)
        case .collection(let collection): .collection(collection.id)
        }
    }
}

extension CollectionTree {
    func entry(_ row: CollectionRowID) -> CollectionEntry? {
        switch row {
        case .folder(let id): (try? folder(id: id)).map(CollectionEntry.folder)
        case .collection(let id): (try? collection(id: id)).map(CollectionEntry.collection)
        }
    }

    /// The same one with the name and the place that it has by now, or nil if it is gone.
    func current(_ entry: CollectionEntry) -> CollectionEntry? { self.entry(entry.row) }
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
            // These are all that there are.
            if let tree { memory.forget(allBut: tree.folders.map { .folder($0.id) }) }
            updateNodes()
            if let row = highlighted, entry(row) == nil {
                highlighted = nil
            }
        }
    }
    /// The same as rows, kept as built.
    private(set) var nodes: [OutlineNodeSnapshot<CollectionRowID>] = []
    var couldNotRead = false
    /// Which of the smart collections find fewer photos because folders have new names.
    let renamed = RenamedCollections()
    /// The number of the newest read, so that an older one that ends later changes nothing.
    @ObservationIgnored var lastRead = 0
    /// The row that the user clicked, went to with the arrow keys, moved or renamed. A smart
    /// collection opens after a click or an arrow key, and a collection folder is only highlighted.
    /// Something new isn't: the user didn't choose it.
    var highlighted: CollectionRowID?
    /// The row that the list was asked to show last.
    private(set) var revealed: OutlineReveal<CollectionRowID>?
    /// Which rows are open, also while the list is hidden and after chidori was quit.
    @ObservationIgnored let memory: OutlineMemory<CollectionRowID>
    /// Whether the keys go to the list. Only then `⌘⌫` is about what is highlighted in it.
    var hasKeyboard = false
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
    /// The sheet that asks for a name.
    var naming: CollectionNaming?
    /// The sheet for a new smart collection or the rules of an old one.
    var editor: CollectionEditor? {
        didSet {
            guard oldValue !== editor else { return }
            oldValue?.matches.stop()
            // macOS keeps the views of a closed sheet for a while.
            oldValue?.drag.end()
        }
    }
    /// The smart collection whose rules this version can't read. The user is asked whether to
    /// replace them.
    var toReplaceRules: CollectionReference?
    /// The smart collection that the user is asked about before it is deleted.
    var toDelete: CollectionReference?
    /// The collection folder that the user is asked about before it is deleted.
    var folderToDelete: CollectionFolderDeletion?
    /// Whether a sheet or a question about smart collections is open. Only one can be at a time,
    /// whatever it is about.
    var isAsking: Bool {
        editor != nil || filterToSave != nil || naming != nil || toReplaceRules != nil || toDelete != nil
            || folderToDelete != nil
    }
    var error: CollectionActionError? {
        // It belongs to one message. Whoever shows that sets it afterward.
        didSet { openEditorAgain = nil }
    }
    /// Opens the sheet that `error` says couldn't be opened, if that can work the next time.
    var openEditorAgain: (@MainActor () async -> Void)?
    /// Whether the photos of the open one still fit.
    let comparison = PhotoComparison()
    /// How many photos each one has.
    let counts: CollectionCounts

    /// - Parameters:
    ///   - defaults: Where it is saved which rows are open, or nil to keep that in memory.
    ///   - pauseBetweenCounts: See `CollectionCounts`.
    init(defaults: UserDefaults?, pauseBetweenCounts: @escaping @Sendable () async throws -> Void) {
        memory = OutlineMemory(savedIn: defaults, as: "openCollectionFolders")
        counts = CollectionCounts(pause: pauseBetweenCounts)
        counts.rowsInView = { [memory] in memory.idsInView() }
    }

    /// Whether the sidebar has them. Not before they were read, or it would say for a moment
    /// that there are none.
    var isShown: Bool { tree != nil || couldNotRead }

    /// What the heading says while the list is hidden: which one is open, or else how many there are.
    /// Nothing about the number while they can't be read.
    var summary: SectionSummary? {
        if let open = requested.flatMap(collection) {
            CollectionText.openInside(CollectionText.name(open.name))
        } else if !couldNotRead, let tree {
            CollectionText.inside(count: tree.collections.count)
        } else {
            nil
        }
    }

    /// Highlights a row after a change, and opens and scrolls the list so far that it can be seen.
    func show(_ row: CollectionRowID) {
        highlighted = row
        revealed = OutlineReveal(id: row, number: (revealed?.number ?? 0) + 1)
    }

    /// The same for something new, but what is highlighted stays so. Then the next new one goes to
    /// the same place (`folderForNew`).
    func showNew(_ row: CollectionRowID) {
        revealed = OutlineReveal(id: row, number: (revealed?.number ?? 0) + 1, needsSelection: false)
    }

    /// The smart collection that the Library menu is about.
    var highlightedCollection: CollectionReference? {
        if case .collection(let id) = highlighted { collection(id) } else { nil }
    }

    /// What is highlighted, for the items of the Library menu that are about either.
    var highlightedEntry: CollectionEntry? { highlighted.flatMap(entry) }

    /// The one that is highlighted, or nil if that is a smart collection.
    var highlightedFolder: CollectionFolder? {
        if case .folder(let id) = highlighted { try? tree?.folder(id: id) } else { nil }
    }

    /// The collection folder that something new goes into: the one in this row, or the one that the
    /// smart collection in it is in. Nil is the top level.
    func folderForNew(at row: CollectionRowID?) -> Int64? {
        switch row {
        case .folder(let id): id
        case .collection(let id): collection(id)?.folderID
        case nil: nil
        }
    }

    /// What a row stands for, or nil if that is gone.
    func entry(_ row: CollectionRowID) -> CollectionEntry? {
        tree?.entry(row)
    }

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

    /// Where a smart collection can be: at the top level, or in one of the collection folders, in the
    /// order of the list.
    var places: [CollectionPlace] {
        func folders(in nodes: [OutlineNodeSnapshot<CollectionRowID>]) -> [Int64] {
            nodes.flatMap { node -> [Int64] in
                if case .folder(let id) = node.id { [id] + folders(in: node.children) } else { [] }
            }
        }
        return [CollectionPlace(folderID: nil, path: CollectionText.topLevel)] + folders(in: nodes).map {
            CollectionPlace(folderID: $0, path: CollectionText.path(ofFolder: $0, in: tree))
        }
    }

    /// In the order of the list, also those in closed folders.
    private func collectionIDs(in nodes: [OutlineNodeSnapshot<CollectionRowID>]) -> [Int64] {
        nodes.flatMap { node in
            if case .collection(let id) = node.id { [id] } else { collectionIDs(in: node.children) }
        }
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
        counts.show(collectionIDs(in: nodes))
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
    /// Whether the user has agreed already, but to something else than what is in it by now.
    var isAskedAgain = false
}

/// Why something couldn't be done with a smart collection or a collection folder.
///
/// Each `why` is from `AppModel.whyNotChanged(_:)`.
enum CollectionActionError: Error, Equatable {
    case tooManyRules
    /// A keyword or the folder of the filter was deleted.
    case filterTargetGone(name: String)
    case notSaved(name: String, why: String)
    /// The collection folder that it should go into was deleted.
    case placeGone(name: String)
    /// The window didn't know this one yet, or couldn't read the list.
    case nameTaken(by: CollectionEntry)
    /// Its rules couldn't be read. Without a name, a new one couldn't be started.
    case notEditable(name: String?, CollectionProblem?)
    /// The rules of this one couldn't be read for a new one. Without a problem, trying again may help.
    case nothingLike(name: String, CollectionProblem?)
    case notDuplicated(name: String, CollectionProblem)
    case couldNotDuplicate(name: String, why: String)
    case notMoved(name: String, reason: String)
    case notDeleted(name: String, why: String)
    /// Others use it, whose names these are.
    case inUse(name: String, by: [String])
    case folderNotDeleted(name: String, why: String)
    /// Others outside the collection folder use a smart collection in it. These are their names.
    case folderInUse(name: String, by: [String])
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
    ///
    /// - Parameter id: Nil for a new one that isn't saved yet.
    init?(_ error: any Error, of id: Int64?) {
        func other(_ collection: CollectionReference) -> String? {
            collection.id == id ? nil : CollectionText.name(collection.name)
        }
        switch error {
        case CatalogError.deletedTargets(let targets, let collection):
            self = .targetsDeleted(targets, of: other(collection))
        case CatalogError.unreadableSmartCollection(let collection): self = .unreadable(other(collection))
        // Such rules can't be saved again.
        case CatalogError.keywordNotFound(let keyword): self = .targetsDeleted([.keyword(keyword)], of: nil)
        case CatalogError.folderNotFound(let folder): self = .targetsDeleted([.folder(folder)], of: nil)
        case CatalogError.smartCollectionTooLarge: self = .tooLarge
        case CatalogError.smartCollectionNotFound: self = .gone
        default: return nil
        }
    }
}
