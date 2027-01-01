import Foundation
import Observation
import ChidoriDomain
import ChidoriServices

/// What is left to do of the launch while the order of the first folder is worked out, or
/// after the library or that folder couldn't be read.
struct UnfinishedLaunch {
    /// Nil if there was none that can be used.
    let savedState: PersistedBrowserState?
    /// The sort order that chidori opened with. The user can choose another one during the launch.
    let orderAtLaunch: FolderSortOrder
    /// A later library load may find out more.
    var savedFolder: LibraryWorkspaceLoader.SavedFolderMatch
    /// Another one by now means that the user opened a folder.
    let selectionGeneration: Int
}

/// Persisted browser folder, selection and scroll state.
extension AppModel {
    /// Whether the place from the last session is still to be restored.
    var isRestoringBrowserState: Bool { unfinishedLaunch != nil }

    /// Records the visible scroll anchor reported by a grid or filmstrip.
    ///
    /// The item's canonical key is filled from loaded metadata when available
    /// so restored scroll positions are validated against catalog identity,
    /// not only row IDs.
    func recordScrollAnchor(_ anchor: BrowserScrollAnchor, for layout: ThumbnailGridViewLayout) {
        guard anchor.isValid else {
            return
        }
        var enriched = anchor
        if let key = anchor.itemCanonicalKey {
            browserStateItemKeys[anchor.itemID] = key
        } else if let key = browserStateItemKeys[anchor.itemID]
            ?? folderContents?.loadedItems[anchor.itemID]?.path.canonicalKey {
            browserStateItemKeys[anchor.itemID] = key
            enriched = BrowserScrollAnchor(
                itemID: anchor.itemID,
                itemCanonicalKey: key,
                offsetX: anchor.offsetX,
                offsetY: anchor.offsetY
            )
        }
        browserScrollAnchors[layout] = enriched
        recordBrowserStateChange()
    }

    /// Scrolls the grid to its first photo, and leaves the selection as it is.
    func showStart() {
        startAnchor.map(showGrid)
    }

    /// The same with its last photo.
    func showEnd() {
        // At the upper edge, which is farther than the grid can scroll. So it stops at its end.
        openContents?.snapshot.itemIDs.last.map {
            showGrid(at: BrowserScrollAnchor(itemID: $0, offsetX: 0, offsetY: 0))
        }
    }

    private func showGrid(at place: BrowserScrollAnchor) {
        guard loupe == nil else {
            return
        }
        recordScrollAnchor(place, for: .grid)
        scrollRestoreToken += 1
        gridScrollRestore = BrowserScrollRestore(anchor: place, token: scrollRestoreToken)
    }

    /// The first photo where it is in a grid that nobody scrolled.
    var startAnchor: BrowserScrollAnchor? {
        openContents?.snapshot.itemIDs.first.map {
            BrowserScrollAnchor(itemID: $0, offsetX: 0, offsetY: ThumbnailGridMetrics.gridInset)
        }
    }

    /// The view shows another folder, order or filter, or photos of subfolders come or go. What
    /// a refresh finds from now on is new, also while Loupe view is open and there is no grid.
    func forgetNewPhotos() {
        newPhotos = NewPhotosAbove()
        if let contents = folderContents {
            newPhotos.show(contents.snapshot.itemIDs, highestOfAll: filtering.highestID)
        }
        newPhotosAbove = 0
    }

    /// Clears a one-shot scroll restore token after a grid applied it.
    func consumeScrollRestore(token: Int, for layout: ThumbnailGridViewLayout) {
        // The grid of the closed window can still be there for a while. The next one needs it.
        guard !isWindowClosed else {
            return
        }
        switch layout {
        case .grid:
            if gridScrollRestore?.token == token {
                gridScrollRestore = nil
            }
        case .filmstrip:
            if filmstripScrollRestore?.token == token {
                filmstripScrollRestore = nil
            }
        }
    }

    /// Immediately saves any pending debounced browser state, when the app quits.
    func flushBrowserStateSave() {
        browserStateSaveTask?.cancel()
        browserStateSaveTask = nil
        guard isBrowserStateReady,
              let state = currentBrowserState(),
              state.isValid else {
            return
        }
        browserStateSaveGeneration += 1
        let generation = browserStateSaveGeneration
        browserStateWriter.flush(state, generation: generation)
    }

    /// Applies the saved selection and scroll positions once the saved folder is shown
    /// after launch. The window can be open by then, and the user may have chosen another
    /// sort order (`finishLaunch`).
    ///
    /// The saved folder is matched by canonical path, and selected items and
    /// scroll anchors are validated against both snapshot membership and
    /// canonical path when their stored key is available. Invalid pieces are
    /// dropped silently; a normalized state is saved if anything was stale.
    /// The same goes for everything if the user opened another folder meanwhile.
    ///
    /// The views go to their scroll positions, and on to the active photo if it isn't in view there
    /// (`ReturnCause.launch`). A position only counts if it is from the order that chidori opened
    /// with. The user can have chosen another one in a smart collection, while the saved place
    /// stayed that of the folder. The photos must also have been sorted and still be: each launch
    /// makes a new random order, where the photo from before is somewhere else. Without positions,
    /// the views go to the active photo, or begin at the start.
    ///
    /// - Parameter orderAtLaunch: As in `UnfinishedLaunch`.
    func applyRestoredBrowserState(
        _ saved: PersistedBrowserState,
        orderAtLaunch: FolderSortOrder,
        folderID: Int64,
        using environment: AppEnvironment
    ) async {
        guard let contents = folderContents,
              contents.source == .folder(folderID) else {
            return
        }
        let others = saved.otherSelectedItems ?? []
        let savedIDs = [saved.selectedItemID, saved.gridScroll?.itemID, saved.filmstripScroll?.itemID]
            .compactMap { $0 } + others.map(\.id)
        let candidateIDs = Set(savedIDs).intersection(contents.snapshot.itemIDs)
        var fetchedByID: [Int64: MediaItem] = [:]
        if !candidateIDs.isEmpty {
            do {
                let ids = Array(candidateIDs)
                let fetched = try await Task.detached(priority: .userInitiated) {
                    try environment.getMediaItems.execute(ids: ids)
                }.value
                fetchedByID = Dictionary(uniqueKeysWithValues: fetched.map { ($0.id, $0) })
                for item in fetched {
                    browserStateItemKeys[item.id] = item.path.canonicalKey
                }
            } catch {
                // A transient metadata read failure must not clear valid saved
                // selection or scroll state; leave the store untouched.
                return
            }
            // `selectedSource` changes as soon as a folder starts to open, and
            // `folderContents` once it is there.
            guard selectedSource == .folder(folderID),
                  folderContents?.source == .folder(folderID) else {
                return
            }
        }
        func matches(_ itemID: Int64?, _ canonicalKey: String?) -> Bool {
            guard let itemID, candidateIDs.contains(itemID) else {
                return false
            }
            guard let canonicalKey else {
                return true
            }
            guard let item = fetchedByID[itemID] else {
                return false
            }
            return item.path.canonicalKey == canonicalKey
        }
        let selectedOthers = Set(others.filter { matches($0.id, $0.canonicalKey) }.map(\.id))
        let activeID = matches(saved.selectedItemID, saved.selectedItemCanonicalKey)
            ? saved.selectedItemID
            : selectedOthers.isEmpty ? nil : contents.snapshot.itemIDs.first(where: selectedOthers.contains)
        if let activeID {
            selection = MediaSelection(selectedOthers, activeID: activeID)
            // The item may be far beyond the first page, where no cell loads
            // its details. The active one's details are shown anyway.
            if let item = fetchedByID[activeID] {
                showReadItems([item])
            }
        } else {
            selection = MediaSelection()
        }
        // Before chidori saved the order of a place, it was taken for the one at launch.
        let orderOfPlaces = saved.sortOrder ?? orderAtLaunch
        // Both, because the user may have canceled the first order or chosen another one meanwhile.
        let hasSamePlaces = orderOfPlaces == orderAtLaunch && orderAtLaunch != .random && folderSortOrder != .random
        scrollRestoreToken += 1
        let token = scrollRestoreToken
        if hasSamePlaces, let grid = saved.gridScroll,
           grid.isValid,
           matches(grid.itemID, grid.itemCanonicalKey) {
            gridScrollRestore = BrowserScrollRestore(anchor: grid, token: token, cause: .launch)
            browserScrollAnchors[.grid] = grid
        } else {
            gridScrollRestore = nil
            browserScrollAnchors.removeValue(forKey: .grid)
        }
        if hasSamePlaces, let filmstrip = saved.filmstripScroll,
           filmstrip.isValid,
           matches(filmstrip.itemID, filmstrip.itemCanonicalKey) {
            filmstripScrollRestore = BrowserScrollRestore(anchor: filmstrip, token: token, cause: .launch)
            browserScrollAnchors[.filmstrip] = filmstrip
        } else {
            filmstripScrollRestore = nil
            browserScrollAnchors.removeValue(forKey: .filmstrip)
        }
        if let current = currentBrowserState(), current != saved {
            scheduleBrowserStateSave(current)
        }
    }

    /// The open folder, or one above it, can have got another name outside chidori. The next launch finds the folder
    /// and its photos only by their new paths.
    ///
    /// - Parameter before: The open folder as it was before the library was read again.
    func saveNewPath(of before: Folder) {
        guard let folder = folderContents?.folder, folder.id == before.id else { return }
        let (old, new) = (before.path.canonicalKey, folder.path.canonicalKey)
        guard old != new else { return }
        func moved(_ key: String) -> String { key.hasPrefix(old + "/") ? new + key.dropFirst(old.count) : key }
        browserStateItemKeys = browserStateItemKeys.mapValues(moved)
        browserScrollAnchors = browserScrollAnchors.mapValues {
            BrowserScrollAnchor(
                itemID: $0.itemID, itemCanonicalKey: $0.itemCanonicalKey.map(moved), offsetX: $0.offsetX,
                offsetY: $0.offsetY)
        }
        recordBrowserStateChange()
    }

    /// Schedules a debounced save of the current folder, selection and anchors.
    func recordBrowserStateChange() {
        guard isBrowserStateReady else {
            return
        }
        fetchBrowserStateItemKeys(for: savedSelectionIDs.filter {
            browserStateItemKeys[$0] == nil && folderContents?.loadedItems[$0] == nil
        })
        guard let state = currentBrowserState() else {
            return
        }
        scheduleBrowserStateSave(state)
    }

    /// The selected items to save: all of them, or only the active one if there are
    /// too many.
    private var savedSelectionIDs: Set<Int64> {
        selection.count <= PersistedBrowserState.selectionLimit
            ? selection.itemIDs
            : Set([selection.activeID].compactMap { $0 })
    }

    /// Fetches the canonical keys of selected items that aren't loaded, so the
    /// saved selection remains identity-checked.
    private func fetchBrowserStateItemKeys(for ids: Set<Int64>) {
        let itemIDs = ids.subtracting(browserStatePendingKeyFetches)
        guard !itemIDs.isEmpty, let environment else {
            return
        }
        browserStatePendingKeyFetches.formUnion(itemIDs)
        Task { [weak self] in
            defer { self?.browserStatePendingKeyFetches.subtract(itemIDs) }
            let items: [MediaItem]
            do {
                items = try await Task.detached(priority: .userInitiated) {
                    try environment.getMediaItems.execute(ids: Array(itemIDs))
                }.value
            } catch {
                return
            }
            guard let self, !items.isEmpty else {
                return
            }
            for item in items {
                self.browserStateItemKeys[item.id] = item.path.canonicalKey
            }
            if let state = self.currentBrowserState() {
                self.scheduleBrowserStateSave(state)
            }
        }
    }

    /// Nil while a smart collection is in view: the next launch opens the folder from before,
    /// so its place stays saved.
    private func currentBrowserState() -> PersistedBrowserState? {
        guard folderContents?.source.collectionID == nil, let root = currentSnapshot?.rootFolder,
              let status = currentSnapshot?.volumeStatus,
              // While another folder opens, the selection and the scroll positions are
              // still about this one.
              let folder = folderContents?.folder
                  ?? folderRows.first(where: { $0.folder.id == selectedFolderID })?.folder else {
            return nil
        }
        func canonicalKey(of id: Int64) -> String? {
            if let key = folderContents?.loadedItems[id]?.path.canonicalKey {
                browserStateItemKeys[id] = key
                return key
            }
            return browserStateItemKeys[id]
        }
        let others = savedSelectionIDs.filter { $0 != selectedItemID }.sorted()
            .map { SavedSelectedItem(id: $0, canonicalKey: canonicalKey(of: $0)) }
        return PersistedBrowserState(
            volumeIdentityKey: status.identity.canonicalKey,
            rootCanonicalKey: root.path.canonicalKey,
            folderID: folder.id,
            folderCanonicalKey: folder.path.canonicalKey,
            selectedItemID: selectedItemID,
            selectedItemCanonicalKey: selectedItemID.flatMap(canonicalKey),
            otherSelectedItems: others.isEmpty ? nil : others,
            gridScroll: browserScrollAnchors[.grid],
            filmstripScroll: browserScrollAnchors[.filmstrip],
            sortOrder: folderSortOrder
        )
    }

    private func scheduleBrowserStateSave(_ state: PersistedBrowserState) {
        guard state.isValid else {
            return
        }
        browserStateSaveTask?.cancel()
        browserStateSaveGeneration += 1
        let generation = browserStateSaveGeneration
        let writer = browserStateWriter
        let delay = browserStateSaveDelay
        browserStateSaveTask = Task {
            do {
                try await Task.sleep(for: delay)
            } catch {
                return
            }
            guard !Task.isCancelled else {
                return
            }
            await writer.save(state, generation: generation)
        }
    }
}
