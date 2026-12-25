import ChidoriDomain

/// Quitting without losing a label or keyword that still waits to be saved.
///
/// Only writes to the local catalog are waited for. Each of them ends by itself, so there
/// is no time limit: after one, the changes that are left would be lost without a word.
extension AppModel {
    /// Whether chidori can quit now. If not, `whenSaved` is called once all changes are in
    /// the catalog, or have failed. Asking again meanwhile doesn't call it twice.
    func canQuit(whenSaved: @escaping @MainActor () -> Void) -> Bool {
        guard unsavedChange != nil else {
            return true
        }
        guard !isQuitting else {
            return false
        }
        isQuitting = true
        endWindowUpdate()
        Task {
            // Each time anew, because the user can go on changing photos until the end.
            while let change = unsavedChange {
                await change.value
            }
            // Nothing can come in between: there is no `await` after the last look.
            whenSaved()
        }
        return false
    }

    /// The last change that runs or waits, or nil if all are in the catalog. Each of these
    /// tasks says itself that it is done, before it ends. Otherwise the loop above could
    /// find the same one again without end.
    private var unsavedChange: Task<Void, Never>? {
        runningChangeCount > 0 ? newestChange : folderLabeling
    }

    /// Brings the window up to date after a change, which can take seconds: it may load the
    /// library again, which asks the NAS, or look for the photos that fit the filter. The
    /// next change waits for that, but not once the user has chosen to quit. The update then
    /// goes on by itself, for as long as the app is there.
    ///
    /// Only for use inside `afterEarlierChanges`, so there is never more than one that
    /// something waits for.
    func unlessQuitting(_ update: @escaping @MainActor (AppModel) async -> Void) async {
        guard !isQuitting else {
            Task { await update(self) }
            return
        }
        // Waits until something calls `resume`: the end of the update, or `canQuit`.
        await withCheckedContinuation { continuation in
            windowUpdate = continuation
            Task {
                await update(self)
                endWindowUpdate()
            }
        }
    }

    /// Calling `resume` twice would be an error, so it forgets the continuation.
    private func endWindowUpdate() {
        windowUpdate?.resume()
        windowUpdate = nil
    }
}
