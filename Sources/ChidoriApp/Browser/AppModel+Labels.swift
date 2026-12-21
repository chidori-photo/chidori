import Foundation
import Observation
import ChidoriDomain
import ChidoriServices

/// User-facing failures for color-label actions.
extension AppModel {
    enum LabelActionError: Error, Equatable, Sendable {
        case folderNotFound
        case itemNotFound
        case failed

        var userMessage: String {
            "Couldn't update the color label. Try again."
        }
    }

    /// Stub: sets or clears a folder's color label.
    func setFolderLabel(_ label: Label?, for folderID: Int64) async {
        labelError = .failed
    }

    /// Stub: sets or clears the selected media item's color label.
    func setSelectedItemLabel(_ label: Label?) async {
        labelError = .failed
    }
}
