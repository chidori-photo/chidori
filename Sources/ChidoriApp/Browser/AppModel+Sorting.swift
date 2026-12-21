import Foundation
import Observation
import ChidoriDomain
import ChidoriServices

/// User-set folder ordering and reshuffle actions.
extension AppModel {
    enum SortActionError: Error, Equatable, Sendable {
        case folderNotFound
        case failed

        var userMessage: String {
            "Couldn't change the folder order. Try again."
        }
    }

    /// Stub: changes and persists the folder sort order.
    func setFolderSortOrder(_ order: FolderSortOrder) async {
        sortError = .failed
    }

    /// Stub: assigns new random keys to the current folder.
    func reshuffleCurrentFolder() async {
        sortError = .failed
    }
}
