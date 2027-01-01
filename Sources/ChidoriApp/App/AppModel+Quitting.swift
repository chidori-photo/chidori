import ChidoriDomain

/// Quitting without losing a label or keyword that still waits to be saved.
///
/// Only writes to the local catalog are waited for. Each of them ends by itself, so there
/// is no time limit: after one, the changes that are left would be lost without a word.
///
/// If one of them fails, is refused or needs an answer, chidori stays open, because the window
/// says so. The next time it quits, unless that happens to a newer change.
///
/// Rules of a smart collection that the user hasn't saved are only asked about, each time.
extension AppModel {
    /// Set from the wish to quit until chidori quits or stays open.
    struct Quitting {
        /// What `failedChangeCount` was without the failures that no message has told yet.
        let failuresBefore: Int
        /// Whether something failed that isn't counted there, because ⌘Z after it doesn't
        /// mean it, such as an undo that was refused. Or ⌘Z does, because some of several folders got
        /// their label. Also set if the user wants to keep on editing rules.
        var hasOtherFailure = false
        /// The last messages about failures. A later change that succeeds takes them away, and so
        /// does a key that did nothing, whose message isn't kept here (`isFailure`).
        var labelError: LabelActionError?
        var folderLabelError: FolderLabelError?
        var ratingError: RatingActionError?
        var keywordError: KeywordActionError?
        var undoProblem: UndoReport?
    }

    /// Whether chidori can quit now. If not, `answer` is called once all changes are in the
    /// catalog or have failed, and says whether it can then. Asking again meanwhile doesn't
    /// call it twice.
    ///
    /// - Parameter showWindow: Called before the window asks whether changed rules can go. `answer`
    ///   then waits for the user, however long that takes. If macOS shuts down, it gives up by itself
    ///   after a while, and nothing is lost.
    func canQuit(
        showWindow: @escaping @MainActor () -> Void = {}, answer: @escaping @MainActor (_ canQuit: Bool) -> Void
    ) -> Bool {
        // The field in Settings can still have the keyboard.
        saveTypedLabelNames()
        guard unsavedChange != nil || changedRules != nil else {
            return true
        }
        guard quitting == nil else {
            return false
        }
        // The change that runs can have failed already, and says so only at its end.
        quitting = Quitting(failuresBefore: runningChangeCount > 0 ? toldFailureCount : failedChangeCount)
        endWindowUpdate()
        Task {
            // Each time anew, because the user can go on changing photos until the end.
            while true {
                if let change = unsavedChange {
                    await change.value
                } else if !hasFailedSinceQuitting, let editor = changedRules {
                    showWindow()
                    await editor.askToDiscard()
                    if collections.editor === editor {
                        quitting?.hasOtherFailure = true
                    }
                } else {
                    break
                }
            }
            // Nothing can come in between: there is no `await` after the last look.
            answer(!staysOpen())
        }
        return false
    }

    /// Whether a change failed since the wish to quit. Then chidori goes on as if nobody had
    /// asked, and shows the messages again that later changes took away.
    private func staysOpen() -> Bool {
        guard let quitting, hasFailedSinceQuitting else {
            return false
        }
        self.quitting = nil
        labelError = quitting.labelError ?? labelError
        folderLabelError = quitting.folderLabelError ?? folderLabelError
        ratingError = quitting.ratingError ?? ratingError
        keywordError = quitting.keywordError ?? keywordError
        if undoReport?.kind != .problem, let problem = quitting.undoProblem {
            undoReport = problem
        }
        return true
    }

    private var hasFailedSinceQuitting: Bool {
        quitting.map { $0.hasOtherFailure || failedChangeCount != $0.failuresBefore } ?? false
    }

    /// The sheet with rules that would be lost.
    private var changedRules: CollectionEditor? {
        collections.editor.flatMap { $0.hasChanges ? $0 : nil }
    }

    /// The last change that runs or waits, or nil if all are in the catalog. Each of these
    /// tasks says itself that it is done, before it ends. Otherwise the loop above could
    /// find the same one again without end.
    private var unsavedChange: Task<Void, Never>? {
        runningChangeCount > 0 ? newestChange : nil
    }

    /// Brings the window up to date after a change, which can take seconds: it may load the
    /// library again, which asks the NAS, or look for the photos that fit the filter. The
    /// next change waits for that, but not once the user has chosen to quit. The update then
    /// goes on by itself, for as long as the app is there.
    ///
    /// Only for use inside `afterEarlierChanges`, so there is never more than one that
    /// something waits for.
    func unlessQuitting(_ update: @escaping @MainActor (AppModel) async -> Void) async {
        // `immediate` runs the update at once until it first has to wait. Until
        // `readRefusedItems` has begun, the next click could change a photo that nobody chose.
        guard quitting == nil else {
            Task.immediate { await update(self) }
            return
        }
        // Waits until something calls `resume`: the end of the update, or `canQuit`.
        await withCheckedContinuation { continuation in
            windowUpdate = continuation
            Task.immediate {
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
