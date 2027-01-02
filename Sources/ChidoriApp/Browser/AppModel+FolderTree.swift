import Foundation
import ChidoriDomain
import ChidoriServices

/// Exploring folders in the tree before they are indexed (#158).
extension AppModel {
    /// Why an expanded folder couldn't be listed.
    struct FolderListingError: Equatable, Sendable {
        enum Reason: Equatable, Sendable {
            case volumeUnavailable
            case volumeDisconnected
            case permissionDenied
            case timedOut
            case notFound
            case failed
        }

        let folderName: String
        let reason: Reason

        /// Whether the NAS not answering can be all that went wrong. A listing that took too
        /// long counts, because during a stall that is how it ends.
        var isAboutVolume: Bool {
            [.volumeUnavailable, .volumeDisconnected, .timedOut].contains(reason)
        }

        /// A volume that is mounted needs no connecting.
        func userMessage(volume: VolumeAvailability) -> String {
            if reason == .volumeDisconnected, volume != .unavailable {
                return "The volume disconnected while opening “\(folderName)”. Expand the folder again."
            }
            return userMessage
        }

        var userMessage: String {
            switch reason {
            case .volumeUnavailable:
                return "The volume isn't mounted. Connect it, then expand “\(folderName)” again."
            case .volumeDisconnected:
                return "The volume disconnected while opening “\(folderName)”. Connect it again, then expand the folder again."
            case .permissionDenied:
                return "No permission to open “\(folderName)”. Check it in Finder, then expand it again."
            case .timedOut:
                return "“\(folderName)” took too long to answer. Expand it again to try once more."
            case .notFound:
                return "“\(folderName)” wasn't found on the NAS. If it is still there in Finder, expand it again."
            case .failed:
                return "Couldn't look inside “\(folderName)”. Expand it again to try once more."
            }
        }
    }

    /// Finds the subfolders of a folder the user expanded, and shows them. Known
    /// ones are in the tree already.
    ///
    /// Works at any time, also while indexing or a rescan runs: neither waits for
    /// the other (`ListSubfolders`). Canceling the calling task gives up on it.
    /// - Returns: False if it failed, so that the tree lets the user try again.
    func listSubfolders(of folderID: Int64) async -> Bool {
        guard let environment else {
            return false
        }
        folderListingError = nil
        do {
            // `execute` isn't bound to an actor, so it leaves the main thread.
            guard let listing = try await environment.listSubfolders.execute(folderID: folderID) else {
                // Nil although the tree offers to list the folder: a check or job has indexed it or found it
                // missing, and may tell the window only much later. So the tree reads it now (#1463).
                if folderList.known([folderID]).first?.isListedWhenExpanded == true {
                    await loadLibrary(using: environment, refreshing: .folderList)
                }
                return true
            }
            let listBefore = folderList
            await changeFolderList { $0.showing(listing) }
            let foundNew = folderList !== listBefore
            // The row says "Loading…" until this method returns. The subfolders
            // are shown now, so nobody waits for the rest, which can take long on
            // a slow NAS.
            Task {
                if foundNew {
                    // Updates the folder counts.
                    await loadLibrary(using: environment)
                }
                // Its own failure doesn't matter here: the listing worked, and
                // expanding the folder again checks the others again.
                if (try? await environment.indexer.updateKnownSubfolders(from: listing)) == true {
                    await loadLibrary(using: environment, refreshing: .folderList)
                }
            }
            return true
        } catch is CancellationError {
            return false
        } catch {
            let name = folderRows.first { $0.folder.id == folderID }?.folder.displayName
            let reason = Self.listingFailure(error)
            folderListingError = FolderListingError(folderName: name ?? "folder", reason: reason)
            if reason == .volumeDisconnected {
                suspectNAS()
            }
            if reason == .volumeUnavailable || reason == .volumeDisconnected {
                // The row says "Loading…" until this method returns.
                Task { await lookAtVolume() }
            }
            return false
        }
    }

    /// The mark of the open folder. The folder itself is read more often than the
    /// tree while a job runs, so what the window says about it never lags
    /// behind. Nil for a smart collection.
    var openFolderMark: FolderMark? {
        folderContents?.folder.map { folder in
            folderList.marks.mark(
                for: folder,
                isBeingRead: Self.isBeingRead(folder, readingFolderIDs)
                    || Self.isBeingRead(folder, indexProgress?.readingFolderIDs ?? [])
            )
        }
    }

    /// Whether the open folder itself is being read, and not only one inside it. The
    /// progress tells first that it began, and the tree that it ended.
    var isReadingOpenFolder: Bool {
        guard let folder = folderContents?.folder, folder.indexState == .indexing else {
            return false
        }
        return [readingFolderIDs.first, indexProgress?.readingFolderIDs.first].contains(folder.id)
    }

    /// The marks of the folders being indexed, by folder. They aren't part of `folderNodes`, so
    /// that the tree isn't built again whenever the next folder is read.
    var indexingMarks: [Int64: OutlineMark] {
        var marks: [Int64: OutlineMark] = [:]
        for folder in folderList.known(readingFolderIDs) where Self.isBeingRead(folder, readingFolderIDs) {
            marks[folder.id] = folderList.marks.mark(for: folder, isBeingRead: true).outlineMark
        }
        return marks
    }

    /// - Parameter path: The folder being read, and then those above it. That one may be
    ///   done already in what was read of `folder` since.
    private static func isBeingRead(_ folder: Folder, _ path: [Int64]) -> Bool {
        folder.id == path.first ? folder.indexState == .indexing : path.contains(folder.id)
    }

    // While a folder or smart collection opens, `selectedSource` is that one already, and
    // `folderContents` still has the photos of the one from before.

    /// The contents of what is open, or nil while something else is opening. Whatever the
    /// user does with photos is about these, so meanwhile it does nothing: the photos in
    /// view are about to go.
    var openContents: OpenFolderContents? {
        folderContents.flatMap { $0.source == selectedSource ? $0 : nil }
    }

    /// Whether the photos in view are about to give way to those of another folder or smart
    /// collection.
    var isLeavingFolder: Bool {
        selectedSource != nil && folderContents != nil && openContents == nil
    }

    /// Whether the progress has taken the place of the photos from before. Controls are
    /// disabled only from then on. If they were as soon as `isLeavingFolder` is true, they
    /// would flicker whenever a folder is ready at once.
    var hasLeftFolder: Bool {
        isLeavingFolder && orderProgress != nil
    }

    /// What the window shows: the photos from before stay until the others are there, or
    /// until that takes longer than a moment. Only for showing something, see `openContents`.
    var shownContents: OpenFolderContents? {
        selectedSource == nil || hasLeftFolder ? nil : folderContents
    }

    /// What to name: the folder or smart collection whose photos are in view, or else the one
    /// that opens.
    var namedSource: OpenedSource? {
        shownContents?.opened ?? selectedSource.flatMap(known)
    }

    /// The folder to name, or nil for a smart collection.
    var openFolder: Folder? { namedSource?.folder }

    /// The details of the active photo or video in view, if they are loaded.
    var selectedItem: MediaItem? {
        selectedItemID.flatMap { shownContents?.loadedItems[$0] }
    }

    /// Removes the message about a folder that couldn't be listed.
    func dismissFolderListingError() {
        folderListingError = nil
    }

    /// Replaces the folder list with a changed copy, which is built off the main
    /// actor.
    func changeFolderList(_ change: @escaping @Sendable (FolderList) -> FolderList) async {
        var list: FolderList
        var changed: FolderList
        // Start over if a refresh replaced the list in the meantime.
        repeat {
            list = folderList
            changed = await Task.detached(priority: .userInitiated) { [list] in
                change(list)
            }.value
        } while list !== folderList
        // Assigning the same list again would still update the sidebar.
        if changed !== list {
            folderList = changed
        }
    }

    private static func listingFailure(_ error: any Error) -> FolderListingError.Reason {
        switch error {
        case IndexingError.volumeUnavailable:
            return .volumeUnavailable
        case IndexingError.volumeDisconnected:
            return .volumeDisconnected
        case IndexingError.fileSystemFailure(_, .permissionDenied):
            return .permissionDenied
        case IndexingError.fileSystemFailure(_, .timedOut):
            return .timedOut
        case IndexingError.fileSystemFailure(_, .notFound), IndexingError.fileSystemFailure(_, .notDirectory):
            return .notFound
        default:
            return .failed
        }
    }
}
