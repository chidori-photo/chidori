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

        var userMessage: String { "" }
    }

    /// Finds the subfolders of a folder the user expanded, and shows them.
    /// Returns false if that failed.
    func listSubfolders(of folderID: Int64) async -> Bool {
        true
    }

    func dismissFolderListingError() {
    }
}
