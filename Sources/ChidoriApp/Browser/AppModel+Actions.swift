import Foundation
import Observation
import ChidoriDomain
import ChidoriServices

/// Browser actions for the selected media item.
extension AppModel {
    /// Plain recovery copy for media item action failures.
    static func mediaActionMessage(for error: MediaItemActionError) -> String {
        "Couldn't open this item. Try again."
    }

    func canPerformMediaItemAction(_ action: MediaItemBrowserAction) -> Bool {
        false
    }

    func performMediaItemAction(
        _ action: MediaItemBrowserAction,
        forItemID: Int64? = nil
    ) async {
        mediaActionError = .actionFailed
        mediaActionErrorSequence += 1
    }
}
