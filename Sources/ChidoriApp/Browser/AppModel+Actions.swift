import Foundation
import Observation
import ChidoriDomain
import ChidoriServices

/// What a command found on the NAS.
enum MediaActionTarget: Sendable {
    case item(ResolvedMediaItemAction)
    case folder(path: String)
}

/// Reveal in Finder and Open in External Player, for the selected media item and for
/// folders of the tree. Only one command runs at a time.
extension AppModel {
    /// Plain recovery copy for media item action failures.
    static func mediaActionMessage(for error: MediaItemActionError) -> String {
        switch error {
        case .itemNotFound:
            return "That media item is no longer in the catalog."
        case .itemMoved:
            return "That photo or video has moved or changed. Check it and try again."
        case .itemMissing:
            return "This media item is marked missing. Choose Check Folder for Changes to look for it again."
        case .unsupportedAction:
            return "This action isn't available for this kind of item."
        case .volumeUnavailable:
            return "The volume isn't mounted. Connect it, then try again."
        case .fileNotFound:
            return "This file isn't available at its cataloged location. Choose Check Folder for Changes, or check that the volume is mounted."
        case .folderNotFound:
            return "This folder is no longer where it was. Choose Check for Changes, or check that the volume is mounted."
        case .playerUnavailable:
            return "No video player is available. Install a video player or choose a default app for this file, then try again."
        case .timedOut:
            return "The NAS doesn't answer. Try again later."
        case .actionFailed:
            return "Couldn't open this item. Try again."
        }
    }

    /// Whether the selected item supports the action right now.
    func canPerformMediaItemAction(_ action: MediaItemBrowserAction) -> Bool {
        guard let selectedItemID,
              let item = folderContents?.loadedItems[selectedItemID] else {
            return false
        }
        return canPerformMediaItemAction(action, for: item)
    }

    /// Whether a particular loaded item supports the action right now.
    func canPerformMediaItemAction(
        _ action: MediaItemBrowserAction,
        for item: MediaItem
    ) -> Bool {
        whyMediaActionIsOff == nil && action.applies(to: item)
    }

    /// - Parameter item: The photo or video as the user saw it, if it isn't the active one.
    func performMediaItemAction(
        _ action: MediaItemBrowserAction,
        of item: MediaItem? = nil
    ) async {
        guard whyMediaActionIsOff == nil, let item = item ?? selectedItem, isStillThere(item) else {
            return
        }
        await runMediaAction(.item(item, action), about: item) {
            let found = try await $0.execute(itemID: item.id, action: action)
            // The catalog can know it before the window does.
            guard !found.item.isAnotherPhoto(than: item) else {
                throw MediaItemActionError.itemMoved
            }
            return .item(found)
        } name: {
            item.displayName
        }
    }

    /// Whether the view has this item, and it stands for the same photo as when the user saw it.
    ///
    /// - Parameter seen: Nil if its details weren't loaded. Then nobody can tell whether it is
    ///   another photo.
    func shows(_ itemID: Int64, as seen: MediaItem?) -> Bool {
        guard let contents = openContents, contents.snapshot.itemIDs.contains(itemID) else {
            return false
        }
        guard let seen, let item = contents.loadedItems[itemID] else {
            return true
        }
        return !item.isAnotherPhoto(than: seen)
    }

    /// Whether a command can begin for a photo. A context menu can have been open for a while,
    /// so if not, a message says why nothing happens.
    private func isStillThere(_ item: MediaItem) -> Bool {
        guard !shows(item.id, as: item) else {
            return true
        }
        setMediaActionError(.itemMoved, itemName: item.displayName)
        return false
    }

    private func setMediaActionError(_ error: MediaItemActionError, itemName: String?) {
        mediaActionErrorItemName = itemName
        mediaActionError = error
        mediaActionErrorSequence += 1
    }

    /// The folder that Reveal in Finder shows: the only one of these, unless it is missing.
    func folderToReveal(among folderIDs: [Int64]) -> Folder? {
        guard folderIDs.count == 1, let folder = folderList.known(folderIDs).first, !folder.isMissing else {
            return nil
        }
        return folder
    }

    /// What the toolbar says about where a photo is, or nil if the view has only one folder or
    /// the photo is directly in the open one. In a smart collection it is always there, because
    /// equal names would look alike.
    func folderToName(for item: MediaItem) -> String? {
        guard let contents = shownContents else {
            return nil
        }
        switch contents.opened {
        case .folder(let folder):
            return contents.snapshot.population.includesSubfolders
                ? FolderSortText.subfolder(of: item, in: folder) : nil
        case .collection:
            return folderRows.first.map { FolderSortText.folder(of: item, inLibrary: $0.folder) }
        }
    }

    static let goToFolderTitle = "Go to Folder"

    /// The folder of a photo in view, unless it is the open one.
    func folderToGoTo(for item: MediaItem) -> Folder? {
        folderContents?.source == .folder(item.folderID) ? nil : folderList.known([item.folderID]).first
    }

    /// Opens the folder of a photo and shows it there. Like any folder that opens, it has no
    /// filter that could hide the photo.
    func goToFolder(of item: MediaItem) async {
        guard !isLeavingFolder, let folder = folderToGoTo(for: item), isStillThere(item) else {
            return
        }
        await selectFolder(folder.id, activating: item)
    }

    /// Why most things are off for the moment while `isLeavingFolder`.
    var whatIsOpening: String {
        selectedSource?.collectionID == nil ? "A folder is still opening." : "A smart collection is still opening."
    }

    /// Why nothing can be shown in Finder or opened for the moment, or nil if it can.
    var whyMediaActionIsOff: String? {
        if isPerformingMediaItemAction {
            return "chidori is still busy with another file or folder."
        }
        return isLeavingFolder ? whatIsOpening : nil
    }

    func canRevealFolder(_ folderIDs: [Int64]) -> Bool {
        whyMediaActionIsOff == nil && folderToReveal(among: folderIDs) != nil
    }

    /// Shows a folder of the tree in Finder.
    func revealFolder(_ folderID: Int64) async {
        await runMediaAction(.folder(folderID), about: nil) {
            .folder(path: try await $0.findFolder(id: folderID))
        } name: {
            folderList.known([folderID]).first?.displayName
        }
    }

    /// Resolves the cataloged path off the main actor and invokes the system
    /// performer on the main actor. Failures use typed errors and plain copy.
    ///
    /// Looking for it can take long while the NAS is slow. If the user goes on to
    /// another photo or folder meanwhile, `mediaActionRevision` changes and this does
    /// nothing more.
    /// - Parameters:
    ///   - action: What Try Again repeats if it fails.
    ///   - item: The photo or video as the user saw it. Nil for a folder.
    ///   - name: What the message calls the photo, video or folder if it fails.
    private func runMediaAction(
        _ action: TryAgain.MediaAction,
        about item: MediaItem?,
        _ find: @escaping @Sendable (ResolveMediaItemAction) async throws -> MediaActionTarget,
        name: () -> String?
    ) async {
        guard !isPerformingMediaItemAction, !isLeavingFolder, let environment else {
            return
        }
        isPerformingMediaItemAction = true
        mediaActionItem = item
        let actionRevision = mediaActionRevision
        defer {
            // Otherwise a newer command may be running.
            if actionRevision == mediaActionRevision {
                isPerformingMediaItemAction = false
            }
        }
        do {
            let resolver = environment.resolveMediaItemAction
            let lookup = Task.detached(priority: .userInitiated) {
                try await find(resolver)
            }
            mediaActionLookup = lookup
            let target = try await lookup.value
            guard actionRevision == mediaActionRevision else {
                return
            }
            switch target {
            case .item(let item):
                try await environment.mediaItemActionPerformer.perform(item)
            case .folder(let path):
                try await environment.mediaItemActionPerformer.revealFolder(atPath: path)
            }
            guard actionRevision == mediaActionRevision else {
                return
            }
            mediaActionError = nil
        } catch {
            guard actionRevision == mediaActionRevision else {
                return
            }
            setMediaActionError(error as? MediaItemActionError ?? .actionFailed, itemName: name())
            tryAgain.mediaAction = action
        }
    }

    /// Ends a command that still waits if its photo is gone from the view, or if its item
    /// stands for another photo by now. Whether it is selected doesn't matter.
    func endMediaItemActionIfPhotoIsGone() {
        guard isPerformingMediaItemAction, let item = mediaActionItem else {
            return
        }
        if shows(item.id, as: item) {
            // After a refresh, only what a cell shows is read again otherwise.
            loadItemsIfNeeded(ids: [item.id])
        } else {
            mediaActionRevision += 1
        }
    }

    /// The message about a failed action, with the name of the photo, video or folder.
    var mediaActionMessage: String? {
        // The volume message says the same then (`volumeMessage`).
        if shownVolume == .noAnswer, mediaActionError?.isAboutVolume == true {
            return nil
        }
        return mediaActionError.map { error in
            let message = Self.mediaActionMessage(for: error)
            return mediaActionErrorItemName.map { "“\($0)”: \(message)" } ?? message
        }
    }

    /// What Try Again beside that message repeats, or nil if it can't help or the user went on.
    var mediaActionToTryAgain: TryAgain.MediaAction? {
        mediaActionError?.canTryAgain == true ? tryAgain.mediaAction : nil
    }

    func tryMediaActionAgain() async {
        guard whyMediaActionIsOff == nil, let action = mediaActionToTryAgain else {
            return
        }
        // So that a second failure is a new message.
        mediaActionError = nil
        switch action {
        case .item(let item, let action): await performMediaItemAction(action, of: item)
        case .folder(let id): await revealFolder(id)
        }
    }

    func dismissMediaActionError() {
        mediaActionError = nil
    }
}

extension MediaItemActionError {
    /// Whether the NAS not answering, or its volume not being mounted, is all that went wrong.
    var isAboutVolume: Bool { self == .volumeUnavailable || self == .timedOut }
}

extension MediaItemBrowserAction {
    /// Whether the action makes sense for this item at all. It can still be off for a moment
    /// (`AppModel.whyMediaActionIsOff`).
    func applies(to item: MediaItem) -> Bool {
        switch self {
        case .revealInFinder: !item.isMissing
        case .openVideoExternally: !item.isMissing && item.kind == .video
        }
    }
}
