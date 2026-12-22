import ChidoriDomain
import ChidoriServices

/// A random order that is being worked out and isn't shown yet.
struct PendingOrder {
    let request: Int
}

/// Showing the open folder in random order (decision 0019). Not built yet: the
/// functions do nothing, so that the tests for them compile and fail.
extension AppModel {
    func applyShuffleSettings(_ change: ShuffleSettingsChange, folderID: Int64? = nil) async {}

    func cancelShuffle() async {}

    func saveShufflePresets(_ presets: ShufflePresets) {}

    func makeShuffleSettingsDraft() async -> (folderID: Int64, draft: ShuffleSettingsDraft)? { nil }
}
