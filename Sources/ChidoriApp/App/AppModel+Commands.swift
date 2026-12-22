import SwiftUI

/// One item of the Library menu.
struct LibraryMenuItem {
    let title: String
    /// Nil if the item has nothing to act on.
    let control: LibraryStatusControl?
    var shortcut: KeyboardShortcut?
}

/// The indexing actions, which the status bar, the menus and the folder's header
/// share.
extension AppModel {
    /// What the status bar says and offers now, or nil without a root folder.
    var libraryStatus: LibraryStatus? {
        guard let snapshot = currentSnapshot, let coverage = snapshot.coverage else {
            return nil
        }
        return LibraryStatus(
            coverage: coverage,
            volume: snapshot.volumeStatus?.availability ?? .available,
            isIndexing: isIndexing,
            isRescanning: isRescanning,
            progress: indexProgress,
            selection: selectionIndexAction,
            canStopRescan: isScheduledRescanning
        )
    }

    /// Whether something runs that only one of can run at a time. A scheduled
    /// rescan gives way to an index job or a folder open, so it doesn't block
    /// starting them.
    var isBusyWithIndexing: Bool {
        isIndexing || (isRescanning && !isScheduledRescanning)
            || isChoosingIndexFolders || isAddingRootFolder
    }

    /// Whether the action can be started now.
    func canPerform(_ control: LibraryStatusControl) -> Bool {
        guard let status = libraryStatus else {
            return false
        }
        switch control {
        case .pause, .checkVolume, .stopRescan:
            return status.controls.contains(control)
        case .resume, .abandon:
            return status.controls.contains(control) && !isBusyWithIndexing
        case .retryFailed:
            return status.offersRetry && status.canStartIndexing && !isBusyWithIndexing
        case .start(let action):
            guard status.canStartIndexing, !isBusyWithIndexing else {
                return false
            }
            switch action {
            case .indexFolders, .chooseFolders, .indexEverything, .reindexEverything:
                return true
            case .indexRemaining:
                // Only while there is something left.
                return status.controls.contains(control) || status.more.contains(action)
            case .checkForChanges:
                // Already checking; Stop ends that first.
                return !isRescanning
                    && (status.controls.contains(control) || status.more.contains(action))
            }
        }
    }

    /// Starts an action, or asks first unless the user has confirmed it.
    func perform(_ control: LibraryStatusControl, isConfirmed: Bool = false) {
        // A rescan, for example, can start while a menu or a question is open.
        guard canPerform(control) else {
            if isBusyWithIndexing {
                indexingError = .busy
            }
            return
        }
        switch control {
        case .pause:
            cancelIndexing()
        case .stopRescan:
            Task { await stopScheduledRescan() }
        case .resume:
            Task { await resumeIndexing() }
        case .abandon:
            if isConfirmed {
                Task { await abandonIndexing() }
            } else {
                isConfirmingAbandon = true
            }
        case .checkVolume:
            Task { await refreshLibrary() }
        case .retryFailed:
            Task { await retryFailedFolders() }
        case .start(let action) where action.needsConfirmation && !isConfirmed:
            actionToConfirm = action
        case .start(let action):
            Task { await action.perform(on: self) }
        }
    }

    /// What Index Folder does with the folders selected in the tree.
    var selectionIndexAction: LibraryIndexAction? {
        folderList.indexAction(for: selectedFolderIDs)
    }

    /// The Library menu, in groups that a line separates.
    var libraryMenu: [[LibraryMenuItem]] {
        func item(
            _ control: LibraryStatusControl,
            _ shortcut: KeyboardShortcut? = nil
        ) -> LibraryMenuItem {
            LibraryMenuItem(title: control.title, control: control, shortcut: shortcut)
        }
        // These two take turns, like Play and Pause.
        let isResumable = libraryStatus?.controls.contains(.resume) == true
        // The same goes for a library where nothing is indexed yet.
        let hasIndexed = (currentSnapshot?.coverage?.indexedFolderCount ?? 0) > 0
        return [
            [
                LibraryMenuItem(
                    title: selectionIndexAction?.folderTitle ?? "Index Folder",
                    control: selectionIndexAction.map { .start($0) },
                    shortcut: KeyboardShortcut("i", modifiers: .command)
                ),
                item(.start(.chooseFolders), KeyboardShortcut("i", modifiers: [.command, .shift])),
                item(.start(.indexRemaining)),
                item(.start(hasIndexed ? .reindexEverything : .indexEverything)),
            ],
            [
                item(isResumable ? .resume : .pause, KeyboardShortcut("p", modifiers: [.command, .control])),
                item(.stopRescan, KeyboardShortcut(".", modifiers: .command)),
                item(.abandon, KeyboardShortcut(.delete, modifiers: [.command, .shift])),
            ],
            [
                item(.start(.checkForChanges), KeyboardShortcut("r", modifiers: [.command, .option])),
                item(.retryFailed, KeyboardShortcut("r", modifiers: .command)),
                item(.checkVolume),
            ],
        ]
    }

    /// The menu that a right-click in the folder tree opens.
    func folderMenu(for folderIDs: [Int64]) -> [OutlineMenuItem] {
        let action = folderList.indexAction(for: folderIDs)
        return [
            OutlineMenuItem(
                title: action?.folderTitle ?? "Index Folder",
                isEnabled: action.map { canPerform(.start($0)) } ?? false
            ) { [weak self] in
                if let action {
                    self?.perform(.start(action))
                }
            },
        ]
    }
}

extension LibraryStatusControl {
    var title: String {
        switch self {
        case .pause: return "Pause Indexing"
        case .resume: return "Resume Indexing"
        case .stopRescan: return "Stop Checking"
        case .abandon: return "Abandon Indexing…"
        case .checkVolume: return "Check Volume Again"
        case .retryFailed: return "Retry Failed Folders"
        case .start(let action): return action.title
        }
    }

    /// The tooltip of its button, where the title doesn't say enough. The
    /// shortcuts belong to the Library menu (`AppModel.libraryMenu`).
    var help: String? {
        switch self {
        case .abandon: return "Stop for good and keep what is already indexed (⇧⌘⌫)"
        case .retryFailed: return "Try to index these folders again (⌘R)"
        case .stopRescan: return "Stop checking folders for changes (⌘.)"
        case .pause, .resume, .checkVolume, .start: return nil
        }
    }

    var accessibilityHint: String {
        switch self {
        case .pause:
            return "Stops indexing so that you can resume it later."
        case .resume:
            return "Continues the queued or paused index job without changing its scope."
        case .stopRescan:
            return "Stops checking folders for changes. Folders stay as they are and fingerprints already saved stay."
        case .abandon:
            return "Removes the queued or paused index job so that you can index other folders. What is already indexed stays."
        case .checkVolume:
            return "Reloads whether the root volume is mounted."
        case .retryFailed:
            return "Indexes the folders that couldn't be read, and their subfolders."
        case .start(let action):
            return action.accessibilityHint
        }
    }
}
