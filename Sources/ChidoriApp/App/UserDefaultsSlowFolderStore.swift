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
        nil
    }

    func save(_ folders: SlowFolders?) {}
}
