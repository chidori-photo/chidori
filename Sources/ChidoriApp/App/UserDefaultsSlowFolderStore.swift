import Foundation
import ChidoriServices

/// Remembers the slow folders of an index job in the app's settings.
///
/// `UserDefaults` is thread-safe but isn't marked `Sendable`, hence the `@unchecked`.
struct UserDefaultsSlowFolderStore: SlowFolderStore, @unchecked Sendable {
    static let key = "slowFoldersOfIndexJob"
    private let defaults: UserDefaults

    /// Has no default value, so that no test uses the real settings by accident.
    init(defaults: UserDefaults) {
        self.defaults = defaults
    }

    func load() -> SlowFolders? {
        guard let stored = defaults.dictionary(forKey: Self.key),
              let jobID = stored["job"] as? Int64,
              let folderIDs = stored["folders"] as? [Int64] else {
            return nil
        }
        return SlowFolders(jobID: jobID, folderIDs: Set(folderIDs))
    }

    func save(_ folders: SlowFolders?) {
        guard let folders else {
            defaults.removeObject(forKey: Self.key)
            return
        }
        defaults.set(["job": folders.jobID, "folders": folders.folderIDs.sorted()] as [String: Any], forKey: Self.key)
    }
}
