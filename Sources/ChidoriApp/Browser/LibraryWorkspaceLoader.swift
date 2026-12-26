import Foundation
import Observation
import ChidoriDomain
import ChidoriServices

/// The parts of the library browser that a refresh must reload even when the
/// library snapshot looks the same.
///
/// An `OptionSet` is Swift's typed bit mask: it combines like a set, so `[]`
/// requests nothing and `[.folderList, .contents]` requests both.
struct BrowserRefresh: OptionSet, Sendable {
    let rawValue: Int

    /// Every known folder, for the folder list.
    static let folderList = BrowserRefresh(rawValue: 1 << 0)
    /// The selected folder's items, for the grid and filmstrip.
    static let contents = BrowserRefresh(rawValue: 1 << 1)
    static let everything: BrowserRefresh = [.folderList, .contents]
}

/// Loads the library snapshot and browser data off the main actor.
///
/// Kept separate from `AppModel` so the main actor only applies finished
/// snapshots and selection results rather than doing catalog reads itself.
enum LibraryWorkspaceLoader {
    enum ContentsUpdate: Sendable {
        case unchanged
        case loaded(FolderContents?)
        /// The folder is new or may have changed, but its order comes from its
        /// ordering session, or from the request that opens it, and not from this load.
        /// `hasPhotosInSubfolders` is nil if this load didn't look (`FolderContents`).
        case inSession(Folder, hasPhotosInSubfolders: Bool?)
        /// A smart collection is open or about to. A load never decides what is in it.
        case inCollection
    }

    /// What a load found out about the folder saved at the end of the last
    /// session.
    enum SavedFolderMatch: Sendable {
        /// The load couldn't tell, for example because the root folder or
        /// volume status is missing. That can be temporary, so the saved state
        /// should be kept.
        case unknown
        /// The folder is in the catalog and has this ID now.
        case found(Int64)
        /// The folder is gone, or belongs to another volume or root.
        case gone
    }

    struct LoadedWorkspace: Sendable {
        let snapshot: LibrarySnapshot
        /// Nil when the folder table was not read. If its rows didn't change,
        /// this is the list from before.
        let folderList: FolderList?
        let selection: PhotoSource?
        let contents: ContentsUpdate
        let browserError: AppModel.BrowserError?
        /// The folder that `browserError` is about.
        var failedSelection: Int64?
        /// Set only when the load was asked to restore a saved folder. A `var`
        /// with a default value can be left out of the generated initializer.
        var savedFolder: SavedFolderMatch = .unknown
    }

    /// Loads the snapshot and, when needed, the folder list and selected folder
    /// items. Runs off the main actor.
    ///
    /// Idle polls skip browser queries. While the selected folder is indexing,
    /// its contents refresh even when aggregate coverage has not changed yet,
    /// so batches inserted mid-folder appear live. The folder table is read again
    /// when the snapshot differs from `folderListSnapshot`, the one that belongs
    /// to `previousFolderList`, but contents are skipped for an already indexed
    /// selected folder. Parts in `refresh` are always reloaded.
    ///
    /// Reading the whole folder table is slow in a large library. While a job
    /// runs, `postponingFolderList` leaves it for a later load, which still finds
    /// the difference between the snapshots.
    ///
    /// Without a `plainOrder`, an ordering session knows the order of the photos, or the
    /// request that opens the folder reads them. Then this only reads the folder.
    ///
    /// A smart collection stays selected, whatever the load finds. Without that, no folder
    /// would be selected, and the load would open the root folder.
    ///
    /// At launch, `savedState` is the state to restore. Its folder is looked up
    /// in the folder list this load reads anyway and, when found, is selected
    /// instead of `preferredSelection`. Without `.folderList` in `refresh` the
    /// list may not be read, and the match stays `.unknown`.
    static func load(
        using environment: AppEnvironment,
        preferredSelection: PhotoSource?,
        previousFolderList: FolderList,
        folderListSnapshot: LibrarySnapshot?,
        postponingFolderList: Bool,
        previousContents: OpenFolderContents?,
        plainOrder: StoredSortOrder?,
        refreshing refresh: BrowserRefresh,
        restoring savedState: PersistedBrowserState? = nil
    ) async throws -> LoadedWorkspace {
        /// The same as `GetFolderContentsPage` finds, for a folder that is open already.
        /// An order with subfolders doesn't use it, and a folder that is still opening finds it
        /// by itself. If the open one has photos, they may be gone by now.
        func photosInSubfolders(of folder: Folder) throws -> Bool? {
            let catalog = environment.catalogStore
            guard let previousContents, previousContents.source == .folder(folder.id),
                  !previousContents.snapshot.population.includesSubfolders,
                  try previousContents.allItems.isEmpty
                      || refresh.contains(.contents) && catalog.photoAndVideoCount(inFolders: [folder.id]) == 0 else {
                return nil
            }
            return try catalog.photosInSubfolders(ofEmpty: folder)
        }
        let snapshot = try await environment.getLibrarySnapshot.execute()
        guard snapshot.rootFolder != nil else {
            return LoadedWorkspace(
                snapshot: snapshot,
                folderList: FolderList(),
                selection: nil,
                contents: .loaded(nil),
                browserError: nil
            )
        }
        if !refresh.contains(.folderList),
           postponingFolderList || snapshot == folderListSnapshot {
            if case .collection = preferredSelection {
                return LoadedWorkspace(
                    snapshot: snapshot,
                    folderList: nil,
                    selection: preferredSelection,
                    contents: .inCollection,
                    browserError: nil
                )
            }
            let selectedIsIndexing = preferredSelection != nil
                && previousContents?.source == preferredSelection
                && previousContents?.folder?.indexState == .indexing
            guard refresh.contains(.contents) || selectedIsIndexing,
                  let folderID = preferredSelection?.folderID else {
                return LoadedWorkspace(
                    snapshot: snapshot,
                    folderList: nil,
                    selection: nil,
                    contents: .unchanged,
                    browserError: nil
                )
            }
            do {
                guard let plainOrder else {
                    guard let folder = try environment.catalogStore.folder(id: folderID) else {
                        throw CatalogError.folderNotFound(folderID)
                    }
                    let hasPhotosInSubfolders = try photosInSubfolders(of: folder)
                    let isUnchanged = !refresh.contains(.contents) && folder == previousContents?.folder
                        && [nil, previousContents?.hasPhotosInSubfolders].contains(hasPhotosInSubfolders)
                    return LoadedWorkspace(
                        snapshot: snapshot,
                        folderList: nil,
                        selection: preferredSelection,
                        contents: isUnchanged
                            ? .unchanged : .inSession(folder, hasPhotosInSubfolders: hasPhotosInSubfolders),
                        browserError: nil
                    )
                }
                let contents = try environment.getFolderContentsPage.execute(
                    folderID: folderID,
                    sortOrder: plainOrder
                )
                if !refresh.contains(.contents),
                   let previousContents,
                   previousContents.folder == contents.folder,
                   previousContents.allItems.itemIDs.count
                       == contents.snapshot.itemIDs.count,
                   [nil, previousContents.hasPhotosInSubfolders].contains(contents.hasPhotosInSubfolders) {
                    return LoadedWorkspace(
                        snapshot: snapshot,
                        folderList: nil,
                        selection: preferredSelection,
                        contents: .unchanged,
                        browserError: nil
                    )
                }
                return LoadedWorkspace(
                    snapshot: snapshot,
                    folderList: nil,
                    selection: preferredSelection,
                    contents: .loaded(contents),
                    browserError: nil
                )
            } catch {
                return LoadedWorkspace(
                    snapshot: snapshot,
                    folderList: nil,
                    selection: preferredSelection,
                    contents: .unchanged,
                    browserError: mapBrowserError(error),
                    failedSelection: folderID
                )
            }
        }
        let rows = try environment.getLibraryFolders.execute()
        let folderList = rows == previousFolderList.rows
            ? previousFolderList
            : FolderList(rows: rows, previous: previousFolderList)
        let savedFolder = savedState.map {
            match($0, in: snapshot, rows: rows)
        } ?? .unknown
        let selection: Int64?
        if case .found(let savedFolderID) = savedFolder {
            selection = savedFolderID
        } else if case .collection = preferredSelection {
            return LoadedWorkspace(
                snapshot: snapshot,
                folderList: folderList,
                selection: preferredSelection,
                contents: .inCollection,
                browserError: nil,
                savedFolder: savedFolder
            )
        } else if let folderID = preferredSelection?.folderID,
           rows.contains(where: { $0.folder.id == folderID }) {
            selection = folderID
        } else {
            selection = rows.first(where: { $0.depth == 0 })?.folder.id
                ?? rows.first?.folder.id
        }
        let selectedFolder = selection.flatMap { id in
            rows.first(where: { $0.folder.id == id })?.folder
        }
        let shouldLoadContents: Bool
        if refresh.contains(.contents) {
            shouldLoadContents = true
        } else if let previousContents, let previousFolder = previousContents.folder, let selection,
                  previousFolder.id == selection,
                  previousFolder.indexState == .indexed,
                  // Without photos, it says whether its subfolders have some.
                  !previousContents.allItems.isEmpty,
                  let selectedFolder,
                  selectedFolder.indexState == .indexed,
                  selectedFolder.path.hasSameDisplaySpelling(as: previousFolder.path) {
            // Another folder finished: this indexed folder's contents are
            // unchanged, so avoid re-decoding a potentially large item list.
            // With a new spelling of its path, its items have new paths too.
            shouldLoadContents = false
        } else {
            shouldLoadContents = true
        }
        guard shouldLoadContents else {
            return LoadedWorkspace(
                snapshot: snapshot,
                folderList: folderList,
                selection: selection.map(PhotoSource.folder),
                contents: .unchanged,
                browserError: nil,
                savedFolder: savedFolder
            )
        }
        if plainOrder == nil, let selectedFolder {
            return LoadedWorkspace(
                snapshot: snapshot,
                folderList: folderList,
                selection: selection.map(PhotoSource.folder),
                contents: .inSession(
                    selectedFolder, hasPhotosInSubfolders: try photosInSubfolders(of: selectedFolder)),
                browserError: nil,
                savedFolder: savedFolder
            )
        }
        do {
            let contents: FolderContents?
            if let selection, let plainOrder {
                contents = try environment.getFolderContentsPage.execute(
                    folderID: selection,
                    sortOrder: plainOrder
                )
            } else {
                contents = nil
            }
            return LoadedWorkspace(
                snapshot: snapshot,
                folderList: folderList,
                selection: selection.map(PhotoSource.folder),
                contents: .loaded(contents),
                browserError: nil,
                savedFolder: savedFolder
            )
        } catch {
            return LoadedWorkspace(
                snapshot: snapshot,
                folderList: folderList,
                selection: nil,
                contents: .loaded(nil),
                browserError: mapBrowserError(error),
                failedSelection: selection,
                savedFolder: savedFolder
            )
        }
    }

    /// Finds the saved folder by volume, root and folder path. IDs aren't
    /// compared because they change when the catalog is rebuilt.
    private static func match(
        _ saved: PersistedBrowserState,
        in snapshot: LibrarySnapshot,
        rows: [LibraryFolderRow]
    ) -> SavedFolderMatch {
        guard let root = snapshot.rootFolder, let status = snapshot.volumeStatus else {
            return .unknown
        }
        guard saved.volumeIdentityKey == status.identity.canonicalKey,
              saved.rootCanonicalKey == root.path.canonicalKey,
              let row = rows.first(where: {
                  $0.folder.path.canonicalKey == saved.folderCanonicalKey
              }) else {
            return .gone
        }
        return .found(row.folder.id)
    }

    private static func mapBrowserError(_ error: Error) -> AppModel.BrowserError {
        if let catalogError = error as? CatalogError,
           case .folderNotFound = catalogError {
            return .folderNotFound
        }
        return .loadFailed
    }
}
