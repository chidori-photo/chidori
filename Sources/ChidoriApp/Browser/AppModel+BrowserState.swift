import Foundation
import Observation
import ChidoriDomain
import ChidoriServices

/// Persisted browser folder, selection and scroll state.
extension AppModel {
    /// Records the visible scroll anchor reported by a grid or filmstrip.
    func recordScrollAnchor(_ anchor: BrowserScrollAnchor, for layout: ThumbnailGridViewLayout) {
    }

    /// Restores saved browser state after the first library load.
    func restoreBrowserStateIfNeeded(using environment: AppEnvironment) async {
    }
}
