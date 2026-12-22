import Foundation
import Observation
import ChidoriDomain
import ChidoriServices

/// Persisted browser folder, selection and scroll state.
extension AppModel {
    /// Records the visible scroll anchor reported by a grid or filmstrip.
    func recordScrollAnchor(_ anchor: BrowserScrollAnchor, for layout: ThumbnailGridViewLayout) {
        guard anchor.isValid else {
            return
        }
        browserScrollAnchors[layout] = anchor
        recordBrowserStateChange()
    }

    /// Restores saved browser state after the first library load.
    ///
    /// State is validated against the current catalog volume, root and folder
    /// table. Invalid state is cleared or normalized silently; a missing item
    /// or scroll anchor is dropped without showing an error banner.
    func restoreBrowserStateIfNeeded(using environment: AppEnvironment) async {
        guard !hasRestoredBrowserState else {
            return
        }
        hasRestoredBrowserState = true
        let saved = savedBrowserState
        savedBrowserState = nil
        guard let saved, saved.isValid else {
            if saved != nil {
                await browserStateWriter.clear()
            }
            isBrowserStateReady = true
            return
        }
        guard let snapshot = currentSnapshot,
              let root = snapshot.rootFolder,
              let status = snapshot.volumeStatus,
              saved.volumeIdentityKey == status.identity.canonicalKey,
              saved.rootCanonicalKey == root.path.canonicalKey,
              folderRows.contains(where: { $0.folder.id == saved.folderID }) else {
            await browserStateWriter.clear()
            isBrowserStateReady = true
            return
        }

        isRestoringBrowserState = true
        if selectedFolderID != saved.folderID
            || folderContents?.folder.id != saved.folderID {
            await selectFolder(saved.folderID)
        }
        guard let contents = folderContents,
              contents.folder.id == saved.folderID else {
            isRestoringBrowserState = false
            isBrowserStateReady = true
            await browserStateWriter.clear()
            return
        }
        if let itemID = saved.selectedItemID,
           contents.snapshot.itemIDs.contains(itemID) {
            selectItem(itemID)
        } else {
            selectedItemID = nil
        }
        scrollRestoreToken += 1
        let token = scrollRestoreToken
        if let grid = saved.gridScroll,
           grid.isValid,
           contents.snapshot.itemIDs.contains(grid.itemID) {
            gridScrollRestore = BrowserScrollRestore(anchor: grid, token: token)
            browserScrollAnchors[.grid] = grid
        } else {
            gridScrollRestore = nil
            browserScrollAnchors.removeValue(forKey: .grid)
        }
        if let filmstrip = saved.filmstripScroll,
           filmstrip.isValid,
           contents.snapshot.itemIDs.contains(filmstrip.itemID) {
            filmstripScrollRestore = BrowserScrollRestore(anchor: filmstrip, token: token)
            browserScrollAnchors[.filmstrip] = filmstrip
        } else {
            filmstripScrollRestore = nil
            browserScrollAnchors.removeValue(forKey: .filmstrip)
        }
        isRestoringBrowserState = false
        isBrowserStateReady = true
        // Normalize a saved state that had stale pieces (for example a
        // missing item or scroll anchor) so the next launch is clean.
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
              let folderID = selectedFolderID else {
            return nil
        }
        return PersistedBrowserState(
            volumeIdentityKey: status.identity.canonicalKey,
            rootCanonicalKey: root.path.canonicalKey,
            folderID: folderID,
            selectedItemID: selectedItemID,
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
