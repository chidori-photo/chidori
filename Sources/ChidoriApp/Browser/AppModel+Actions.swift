import Foundation
import Observation
import ChidoriDomain
import ChidoriServices

/// Browser actions for the selected media item.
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
            return ""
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
        guard !isPerformingMediaItemAction, !isLeavingFolder, !item.isMissing else {
            return false
        }
        switch action {
        case .revealInFinder:
            return true
        case .openVideoExternally:
            return item.kind == .video
        }
    }

    /// Resolves the cataloged path off the main actor and invokes the system
    /// performer on the main actor. Failures use typed errors and plain copy.
    ///
    /// Finding the file can take long while the NAS is slow. If the user goes on to
    /// another photo meanwhile, `mediaActionRevision` changes and this does nothing more.
    func performMediaItemAction(
        _ action: MediaItemBrowserAction,
        forItemID: Int64? = nil
    ) async {
        guard !isPerformingMediaItemAction, !isLeavingFolder, let environment else {
            return
        }
        guard let itemID = forItemID ?? selectedItemID else {
            return
        }
        isPerformingMediaItemAction = true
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
                try await resolver.execute(itemID: itemID, action: action)
            }
            mediaActionLookup = lookup
            let target = try await lookup.value
            guard actionRevision == mediaActionRevision else {
                return
            }
            try await environment.mediaItemActionPerformer.perform(target)
            guard actionRevision == mediaActionRevision else {
                return
            }
            mediaActionError = nil
        } catch let error as MediaItemActionError {
            guard actionRevision == mediaActionRevision else {
                return
            }
            setMediaActionError(error, itemID: itemID)
        } catch {
            guard actionRevision == mediaActionRevision else {
                return
            }
            setMediaActionError(.actionFailed, itemID: itemID)
        }
    }

    /// Whether Reveal in Finder can be chosen now for these folders of the tree.
    func canRevealFolder(_ folderIDs: [Int64]) -> Bool {
        false
    }

    /// Shows a folder in Finder.
    func revealFolder(_ folderID: Int64) async {}

    /// The message about a failed action, with the name of the photo or video.
    var mediaActionMessage: String? {
        mediaActionError.map { error in
            let message = Self.mediaActionMessage(for: error)
            return mediaActionErrorItemName.map { "“\($0)”: \(message)" } ?? message
        }
    }

    func dismissMediaActionError() {
        mediaActionError = nil
    }

    private func setMediaActionError(_ error: MediaItemActionError, itemID: Int64) {
        mediaActionErrorItemName = folderContents?.loadedItems[itemID]?.displayName
        mediaActionError = error
        mediaActionErrorSequence += 1
    }
}
