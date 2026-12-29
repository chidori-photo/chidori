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
        /// This folder couldn't be read.
        case failed(AppModel.BrowserError, folderID: Int64)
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
        /// What `contents` is about. Only a load that read the folder list can find that it is
        /// another one than was requested.
        let selection: PhotoSource?
        let contents: ContentsUpdate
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
        let snapshot = try await environment.getLibrarySnapshot.execute()
        guard snapshot.rootFolder != nil else {
            return LoadedWorkspace(
                snapshot: snapshot, folderList: FolderList(), selection: nil, contents: .loaded(nil))
        }
        let before = PhotosBefore(contents: previousContents, mayHaveChanged: refresh.contains(.contents))
        guard refresh.contains(.folderList) || !postponingFolderList && snapshot != folderListSnapshot else {
            let contents: ContentsUpdate = switch preferredSelection {
            case .collection: .inCollection
            case .folder(let id) where before.mayDiffer(inUnlisted: id):
                readFolder(id, before, plainOrder, using: environment)
            case .folder, nil: .unchanged
            }
            return LoadedWorkspace(
                snapshot: snapshot, folderList: nil, selection: preferredSelection, contents: contents)
        }
        let rows = try environment.getLibraryFolders.execute()
        let folderList = rows == previousFolderList.rows
            ? previousFolderList
            : FolderList(rows: rows, previous: previousFolderList)
        let savedFolder = savedState.map {
            match($0, in: snapshot, rows: rows)
        } ?? .unknown
        let selection = selection(saved: savedFolder, requested: preferredSelection, in: folderList)
        let contents: ContentsUpdate = switch selection {
        case .collection: .inCollection
        case .folder(let id):
            // In `rows`, where a selected folder always is. `folderList` can be the one from before
            // and have the old spelling of its path, because Swift finds two Unicode forms equal.
            try rows.first { $0.folder.id == id }.map {
                try readListed($0.folder, before, plainOrder, using: environment)
            } ?? .loaded(nil)
        case nil: .loaded(nil)
        }
        return LoadedWorkspace(
            snapshot: snapshot, folderList: folderList, selection: selection, contents: contents,
            savedFolder: savedFolder)
    }

    /// What to select once all folders are known: the folder from the last session, or else what
    /// was requested, or else the root folder. Only a folder can be gone from the list. Whether a
    /// smart collection is there finds out who opens it.
    static func selection(
        saved: SavedFolderMatch, requested: PhotoSource?, in folders: FolderList
    ) -> PhotoSource? {
        if case .found(let folderID) = saved {
            return .folder(folderID)
        }
        switch requested {
        case .collection:
            return requested
        case .folder(let folderID) where !folders.known([folderID]).isEmpty:
            return requested
        case .folder, nil:
            return (folders.rows.first { $0.depth == 0 } ?? folders.rows.first).map { .folder($0.folder.id) }
        }
    }

    /// Reads the requested folder without the folder list.
    private static func readFolder(
        _ id: Int64, _ before: PhotosBefore, _ plainOrder: StoredSortOrder?,
        using environment: AppEnvironment
    ) -> ContentsUpdate {
        do {
            if let plainOrder {
                let read = try environment.getFolderContentsPage.execute(folderID: id, sortOrder: plainOrder)
                let isSame = before.isSame(
                    read.folder, count: read.snapshot.itemIDs.count, hasPhotosInSubfolders: read.hasPhotosInSubfolders)
                return isSame ? .unchanged : .loaded(read)
            }
            guard let folder = try environment.catalogStore.folder(id: id) else {
                throw CatalogError.folderNotFound(id)
            }
            let inSubfolders = try photosInSubfolders(of: folder, before, using: environment)
            return before.isSame(folder, count: nil, hasPhotosInSubfolders: inSubfolders)
                ? .unchanged : .inSession(folder, hasPhotosInSubfolders: inSubfolders)
        } catch {
            return .failed(mapBrowserError(error), folderID: id)
        }
    }

    /// Reads the selected folder, which was just read as part of the folder list.
    private static func readListed(
        _ folder: Folder, _ before: PhotosBefore, _ plainOrder: StoredSortOrder?,
        using environment: AppEnvironment
    ) throws -> ContentsUpdate {
        guard before.mayDiffer(inListed: folder) else {
            return .unchanged
        }
        guard let plainOrder else {
            return .inSession(
                folder, hasPhotosInSubfolders: try photosInSubfolders(of: folder, before, using: environment))
        }
        do {
            return .loaded(try environment.getFolderContentsPage.execute(folderID: folder.id, sortOrder: plainOrder))
        } catch {
            return .failed(mapBrowserError(error), folderID: folder.id)
        }
    }

    /// The same as `GetFolderContentsPage` finds, for a folder that is open already.
    /// An order with subfolders doesn't use it, and a folder that is still opening finds it
    /// by itself. If the open one has photos, they may be gone by now.
    private static func photosInSubfolders(
        of folder: Folder, _ before: PhotosBefore, using environment: AppEnvironment
    ) throws -> Bool? {
        let catalog = environment.catalogStore
        guard let contents = before.contents, contents.source == .folder(folder.id),
              !contents.snapshot.population.includesSubfolders,
              try contents.allItems.isEmpty
                  || before.mayHaveChanged && catalog.photoAndVideoCount(inFolders: [folder.id]) == 0 else {
            return nil
        }
        return try catalog.photosInSubfolders(ofEmpty: folder)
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

/// The photos that the window showed when a library load began, and what the load decides from
/// them: whether a folder has to be read, and whether what it read is news.
struct PhotosBefore {
    let contents: OpenFolderContents?
    /// Whether the load was asked for photos (`BrowserRefresh.contents`), because something
    /// changed that the folder itself doesn't show.
    let mayHaveChanged: Bool

    /// Without a new folder list, nothing says that a folder changed. Only one that is being
    /// indexed gets photos meanwhile.
    func mayDiffer(inUnlisted id: Int64) -> Bool {
        mayHaveChanged || contents?.source == .folder(id) && contents?.folder?.indexState == .indexing
    }

    /// Something changed in the library, but often in another folder. One that is and was indexed
    /// has the same photos, so a list that can be long isn't read again.
    func mayDiffer(inListed folder: Folder) -> Bool {
        guard !mayHaveChanged, let contents, let before = contents.folder, before.id == folder.id else {
            return true
        }
        return before.indexState != .indexed || folder.indexState != .indexed
            // Without photos, it says whether its subfolders have some.
            || contents.allItems.isEmpty
            // With a new spelling of its path, its items have new paths too.
            || !folder.path.hasSameDisplaySpelling(as: before.path)
    }

    /// Whether what was read is what the window shows already.
    ///
    /// - Parameters:
    ///   - count: How many items it has, or nil if the load didn't read them.
    ///   - hasPhotosInSubfolders: Nil if nobody looked (`FolderContents`).
    func isSame(_ folder: Folder, count: Int?, hasPhotosInSubfolders: Bool?) -> Bool {
        guard !mayHaveChanged, let contents, contents.folder == folder else {
            return false
        }
        return [nil, contents.allItems.itemIDs.count].contains(count)
            && [nil, contents.hasPhotosInSubfolders].contains(hasPhotosInSubfolders)
    }
}
