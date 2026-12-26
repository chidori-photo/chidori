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
        case .itemMissing:
            return "This media item is marked missing. Refresh the folder to check again."
        case .unsupportedAction:
            return "This action isn't available for this kind of item."
        case .volumeUnavailable:
            return "The volume isn't mounted. Mount it in Finder, then try again."
        case .fileNotFound:
            return "This file isn't available at its cataloged location. Refresh the folder or check that the volume is mounted."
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
        guard let itemID = item?.id ?? selectedItemID else {
            return
        }
        await runMediaAction(about: itemID) {
            .item(try await $0.execute(itemID: itemID, action: action))
        } name: {
            folderContents?.loadedItems[itemID]?.displayName
        }
    }

    /// The folder that Reveal in Finder shows: the only one of these, unless it is missing.
    func folderToReveal(among folderIDs: [Int64]) -> Folder? {
        guard folderIDs.count == 1, let folder = folderList.known(folderIDs).first, !folder.isMissing else {
            return nil
        }
        return folder
    }

    static let goToFolderTitle = "Go to Folder"

    /// The folder of a photo in view, unless it is the open one.
    func folderToGoTo(for item: MediaItem) -> Folder? {
        item.folderID == folderContents?.folder.id ? nil : folderList.known([item.folderID]).first
    }

    /// Opens the folder of a photo and shows it there. Like any folder that opens, it has no
    /// filter that could hide the photo.
    func goToFolder(of item: MediaItem) async {
        guard !isLeavingFolder, let folder = folderToGoTo(for: item) else {
            return
        }
        await selectFolder(folder.id, activating: item.id)
    }

    static let folderIsOpening = "A folder is still opening."

    /// Why nothing can be shown in Finder or opened for the moment, or nil if it can.
    var whyMediaActionIsOff: String? {
        if isPerformingMediaItemAction {
            return "chidori is still busy with another file or folder."
        }
        return isLeavingFolder ? Self.folderIsOpening : nil
    }

    func canRevealFolder(_ folderIDs: [Int64]) -> Bool {
        whyMediaActionIsOff == nil && folderToReveal(among: folderIDs) != nil
    }

    /// Shows a folder of the tree in Finder.
    func revealFolder(_ folderID: Int64) async {
        await runMediaAction(about: nil) {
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
    ///   - itemID: Nil for a folder.
    ///   - name: What the message calls the photo, video or folder if it fails.
    private func runMediaAction(
        about itemID: Int64?,
        _ find: @escaping @Sendable (ResolveMediaItemAction) async throws -> MediaActionTarget,
        name: () -> String?
    ) async {
        guard !isPerformingMediaItemAction, !isLeavingFolder, let environment else {
            return
        }
        isPerformingMediaItemAction = true
        mediaActionItemID = itemID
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
            mediaActionErrorItemName = name()
            mediaActionError = error as? MediaItemActionError ?? .actionFailed
            mediaActionErrorSequence += 1
        }
    }

    /// The app itself made another photo active, for example because a filter hides the
    /// former one. That ends a command about that photo, but not one about a folder or a photo
    /// that wasn't selected.
    func endMediaItemAction(about formerItemID: Int64?) {
        if let formerItemID, formerItemID == mediaActionItemID {
            mediaActionRevision += 1
        }
    }

    /// The message about a failed action, with the name of the photo, video or folder.
    var mediaActionMessage: String? {
        mediaActionError.map { error in
            let message = Self.mediaActionMessage(for: error)
            return mediaActionErrorItemName.map { "“\($0)”: \(message)" } ?? message
        }
    }

    func dismissMediaActionError() {
        mediaActionError = nil
    }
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
