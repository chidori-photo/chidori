import SwiftUI
import ChidoriDomain

/// Folders to index together with everything inside them.
struct FoldersToIndex: Hashable {
    let ids: [Int64]
    /// Whether something in them is left to index. Otherwise everything is
    /// indexed again.
    let hasUnfinished: Bool
}

/// One way to start index work while no index job is active.
enum LibraryIndexAction: Hashable {
    case indexFolders(FoldersToIndex)
    case chooseFolders
    case indexRemaining
    case indexEverything
    case reindexEverything
    case checkForChanges
    /// Looks for changes in these folders and everything inside them.
    case checkFolders([Int64])
}

/// Which index actions the window offers, and which one it suggests.
///
/// The library is indexed in groups of folders (decision 0015), so the folders
/// selected in the tree are suggested while something in them is left to index, and then
/// choosing others while there are any. After that, nothing is suggested: checking for changes
/// starts by itself, so it is only in the details and the Library menu.
/// The root folder never is, because it is also selected before the user has
/// chosen anything.
struct LibraryIndexActions: Equatable {
    let primary: LibraryIndexAction?
    let more: [LibraryIndexAction]

    /// - Parameter selection: What Index Folder does with the folders selected in
    ///   the tree, if it can index them.
    init(coverage: IndexCoverage, selection: LibraryIndexAction? = nil) {
        let check: LibraryIndexAction? = coverage.canCheckForChanges ? .checkForChanges : nil
        // Actions that ask first are those for the whole library.
        let suggested = selection.flatMap { $0.indexesWhatIsLeft && !$0.needsConfirmation ? $0 : nil }
        // Without anything indexed, there is nothing to check either.
        let primary = suggested ?? (coverage.left == .folders || check == nil ? .chooseFolders : nil)
        let hasRemaining = coverage.notIndexedFolderCount + coverage.staleFolderCount > 0
        let everything: [LibraryIndexAction] = switch (coverage.indexedFolderCount > 0, hasRemaining) {
        case (false, _): [.indexEverything]
        case (true, true): [.indexRemaining, .reindexEverything]
        case (true, false): [.reindexEverything]
        }
        self.primary = primary
        more = ([.chooseFolders, check].compactMap { $0 } + everything).filter { $0 != primary }
    }
}

extension LibraryIndexAction {
    /// Whether it indexes something that isn't completely indexed, unlike
    /// indexing the same folders again.
    var indexesWhatIsLeft: Bool {
        switch self {
        case .indexFolders(let folders):
            return folders.hasUnfinished
        case .indexRemaining, .indexEverything:
            return true
        case .chooseFolders, .reindexEverything, .checkForChanges, .checkFolders:
            return false
        }
    }

    /// The button or menu title. "…" means that something else opens first.
    var title: String {
        switch self {
        case .indexFolders(let folders):
            let verb = folders.hasUnfinished ? "Index" : "Reindex"
            return folders.ids.count == 1 ? "\(verb) Folder" : "\(verb) \(folders.ids.count) Folders"
        case .chooseFolders:
            return "Choose Folders…"
        case .indexRemaining:
            return "Index Remaining…"
        case .indexEverything:
            return "Index Everything…"
        case .reindexEverything:
            return "Reindex Everything…"
        case .checkForChanges:
            return "Check for Changes"
        case .checkFolders(let ids):
            return ids.count == 1 ? "Check Folder for Changes" : "Check \(ids.count) Folders for Changes"
        }
    }

    /// The title where it is about selected folders. For the root folder that is
    /// the whole library, but there it would be unclear why.
    var folderTitle: String {
        switch self {
        case .indexEverything, .indexRemaining:
            return "Index Folder…"
        case .reindexEverything:
            return "Reindex Folder…"
        case .checkForChanges:
            return "Check Folder for Changes"
        case .indexFolders, .chooseFolders, .checkFolders:
            return title
        }
    }

    var accessibilityHint: String {
        switch self {
        case .indexFolders(let folders):
            return folders.hasUnfinished
                ? "Indexes what isn't indexed yet or may have changed in the selected folders."
                : "Indexes the selected folders and everything inside them again."
        case .chooseFolders:
            return "Choose one or more folders inside the root folder to index."
        case .indexRemaining:
            return "Indexes only folders that are not indexed or are stale."
        case .indexEverything:
            return "Indexes the whole root folder and its subfolders."
        case .reindexEverything:
            return "Indexes every folder in the root folder again."
        case .checkForChanges:
            return "Rescans indexed folders for files added, changed, renamed or removed outside chidori."
        case .checkFolders:
            return "Looks for files added, changed, renamed or removed in the selected folders and everything inside them."
        }
    }

    /// Whether to ask first, because the action may read the whole library.
    /// Index Remaining does so while the root folder itself isn't indexed.
    var needsConfirmation: Bool {
        switch self {
        case .indexRemaining, .indexEverything, .reindexEverything:
            return true
        case .indexFolders, .chooseFolders, .checkForChanges, .checkFolders:
            return false
        }
    }

    var confirmationTitle: String {
        self == .indexRemaining ? "Index the remaining folders?" : "Index the whole library?"
    }

    /// The time comes from docs/benchmarks/index-reads.md.
    var confirmationMessage: String {
        let scope = self == .indexRemaining
            ? "This reads every folder that isn't indexed yet or is stale. If the root folder is one of them, that is the rest of the library. "
            : "This reads every folder in the root folder. "
        return scope
            + "With millions of photos on a NAS, that can take a day or more. You can pause at any time, and what is already indexed stays."
    }

    @MainActor
    func perform(on model: AppModel) async {
        switch self {
        case .indexFolders(let folders):
            await model.indexFolders(folders.ids, again: !folders.hasUnfinished)
        case .chooseFolders:
            await model.chooseFoldersToIndex()
        case .indexRemaining:
            await model.indexRemaining()
        case .indexEverything, .reindexEverything:
            await model.indexEverything()
        case .checkForChanges:
            await model.rescanIndexedFolders()
        case .checkFolders(let ids):
            await model.checkFolders(ids)
        }
    }
}

extension View {
    /// Asks before running an action that may read the whole library, and before
    /// abandoning a job. The buttons and menus only set what to ask in `model`.
    func confirmsIndexActions(model: AppModel) -> some View {
        // `@Bindable` makes bindings to the properties of an observable object.
        @Bindable var model = model
        return confirmationDialog(
            model.actionToConfirm?.confirmationTitle ?? "",
            // The dialog wants a Bool; showing it means there is an action.
            isPresented: Binding(
                get: { model.actionToConfirm != nil },
                set: { if !$0 { model.actionToConfirm = nil } }
            ),
            presenting: model.actionToConfirm
        ) { action in
            Button("Start Indexing") {
                model.perform(.start(action), isConfirmed: true)
            }
        } message: { action in
            Text(action.confirmationMessage)
        }
        .confirmationDialog("Abandon indexing?", isPresented: $model.isConfirmingAbandon) {
            Button("Abandon Indexing", role: .destructive) {
                model.perform(.abandon, isConfirmed: true)
            }
        } message: {
            Text("You can't resume this job afterwards. What is already indexed stays.")
        }
    }
}
