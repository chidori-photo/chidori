import Foundation
import Observation
import ChidoriDomain
import ChidoriServices

/// Persisted browser folder, selection and scroll state.
extension AppModel {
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
        if enriched.itemCanonicalKey == nil,
           let item = folderContents?.items.first(where: { $0.id == anchor.itemID }) {
            enriched = BrowserScrollAnchor(
                itemID: anchor.itemID,
                itemCanonicalKey: item.path.canonicalKey,
                offsetX: anchor.offsetX,
                offsetY: anchor.offsetY
            )
        }
        browserScrollAnchors[layout] = enriched
        recordBrowserStateChange()
    }

    /// Clears a one-shot scroll restore token after a grid applied it.
    func consumeScrollRestore(token: Int, for layout: ThumbnailGridViewLayout) {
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

    /// Immediately saves any pending debounced browser state, for example
    /// when the window closes or the app terminates.
    func flushBrowserStateSave() {
        browserStateSaveTask?.cancel()
        browserStateSaveTask = nil
        guard isBrowserStateReady,
              let state = currentBrowserState(),
              state.isValid else {
            return
        }
        browserStateStore.save(state)
    }

    /// Applies saved folder contents after the initial library load, before
    /// the workspace becomes interactive.
    ///
    /// The saved folder is matched by canonical path, and selected items and
    /// scroll anchors are validated against both snapshot membership and
    /// canonical path when their stored key is available. Invalid pieces are
    /// dropped silently; a normalized state is saved if anything was stale.
    func applyRestoredBrowserState(
        _ saved: PersistedBrowserState,
        folderID: Int64,
        using environment: AppEnvironment
    ) async {
        guard let contents = folderContents,
              contents.folder.id == folderID else {
            return
        }
        let candidateIDs = Set(
            [saved.selectedItemID, saved.gridScroll?.itemID, saved.filmstripScroll?.itemID]
                .compactMap { $0 }
                .filter { contents.snapshot.itemIDs.contains($0) }
        )
        var fetchedByID: [Int64: MediaItem] = [:]
        if !candidateIDs.isEmpty {
            do {
                let ids = Array(candidateIDs)
                let fetched = try await Task.detached(priority: .userInitiated) {
                    try environment.getMediaItems.execute(ids: ids)
                }.value
                fetchedByID = Dictionary(uniqueKeysWithValues: fetched.map { ($0.id, $0) })
            } catch {
                fetchedByID = [:]
            }
        }
        func matches(_ itemID: Int64?, _ canonicalKey: String?) -> Bool {
            guard let itemID,
                  contents.snapshot.itemIDs.contains(itemID) else {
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
        if matches(saved.selectedItemID, saved.selectedItemCanonicalKey) {
            selectedItemID = saved.selectedItemID
        } else {
            selectedItemID = nil
        }
        scrollRestoreToken += 1
        let token = scrollRestoreToken
        if let grid = saved.gridScroll,
           grid.isValid,
           matches(grid.itemID, grid.itemCanonicalKey) {
            gridScrollRestore = BrowserScrollRestore(anchor: grid, token: token)
            browserScrollAnchors[.grid] = grid
        } else {
            gridScrollRestore = nil
            browserScrollAnchors.removeValue(forKey: .grid)
        }
        if let filmstrip = saved.filmstripScroll,
           filmstrip.isValid,
           matches(filmstrip.itemID, filmstrip.itemCanonicalKey) {
            filmstripScrollRestore = BrowserScrollRestore(anchor: filmstrip, token: token)
            browserScrollAnchors[.filmstrip] = filmstrip
        } else {
            filmstripScrollRestore = nil
            browserScrollAnchors.removeValue(forKey: .filmstrip)
        }
        if let current = currentBrowserState(), current != saved {
            scheduleBrowserStateSave(current)
        }
    }

    /// Schedules a debounced save of the current folder, selection and anchors.
    func recordBrowserStateChange() {
        guard isBrowserStateReady,
              !isRestoringBrowserState,
              let state = currentBrowserState() else {
            return
        }
        scheduleBrowserStateSave(state)
    }

    private func currentBrowserState() -> PersistedBrowserState? {
        guard let root = currentSnapshot?.rootFolder,
              let status = currentSnapshot?.volumeStatus,
              let folderID = selectedFolderID,
              let folder = folderContents?.folder.id == folderID
                  ? folderContents?.folder
                  : folderRows.first(where: { $0.folder.id == folderID })?.folder else {
            return nil
        }
        let selectedKey = selectedItemID.flatMap { id in
            folderContents?.items.first(where: { $0.id == id })?.path.canonicalKey
        }
        return PersistedBrowserState(
            volumeIdentityKey: status.identity.canonicalKey,
            rootCanonicalKey: root.path.canonicalKey,
            folderID: folderID,
            folderCanonicalKey: folder.path.canonicalKey,
            selectedItemID: selectedItemID,
            selectedItemCanonicalKey: selectedKey,
            gridScroll: browserScrollAnchors[.grid],
            filmstripScroll: browserScrollAnchors[.filmstrip]
        )
    }

    private func scheduleBrowserStateSave(_ state: PersistedBrowserState) {
        guard state.isValid else {
            return
        }
        browserStateSaveTask?.cancel()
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
            await writer.save(state)
        }
    }
}
