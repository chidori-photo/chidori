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

        var userMessage: String {
            switch reason {
            case .volumeUnavailable:
                return "The volume isn't mounted. Mount it in Finder, then expand “\(folderName)” again."
            case .volumeDisconnected:
                return "The volume disconnected while opening “\(folderName)”. Reconnect it in Finder, then expand the folder again."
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
            folderListingError = FolderListingError(
                folderName: name ?? "folder",
                reason: Self.listingFailure(error)
            )
            return false
        }
    }

    /// The mark of the open folder. The folder itself is read more often than the
    /// tree while a job runs, so what the window says about it never lags
    /// behind.
    var openFolderMark: FolderMark? {
        folderContents.map { folderList.marks.mark(for: $0.folder) }
    }

    /// Whether the open folder itself is being read, and not only one inside it.
    var isReadingOpenFolder: Bool { false }

    /// The marks in the tree that move, by folder.
    var movingMarks: [Int64: OutlineMark] { [:] }

    /// The contents of the open folder, or nil while another one is opening.
    var openContents: OpenFolderContents? {
        folderContents.flatMap { $0.folder.id == selectedFolderID ? $0 : nil }
    }

    /// The open folder, also while its contents are on their way.
    var openFolder: Folder? {
        openContents?.folder ?? selectedFolderID.flatMap { folderList.known([$0]).first }
    }

    /// The selected photo or video, if its details are loaded.
    var selectedItem: MediaItem? {
        selectedItemID.flatMap { openContents?.loadedItems[$0] }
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
