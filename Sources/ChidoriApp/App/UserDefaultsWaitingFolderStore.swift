import Foundation
import ChidoriServices

/// Remembers in the app's settings since when folders wait for the new names of those in them.
///
/// `UserDefaults` is thread-safe but isn't marked `Sendable`, hence the `@unchecked`.
struct UserDefaultsWaitingFolderStore: WaitingFolderStore, @unchecked Sendable {
    static let key = "foldersWaitingForNewNames"
    private let defaults: UserDefaults

    /// Has no default value, so that no test uses the real settings by accident.
    init(defaults: UserDefaults) {
        self.defaults = defaults
    }

    func load() -> [Int64: Int64] {
        let stored = defaults.dictionary(forKey: Self.key) ?? [:]
        return stored.reduce(into: [:]) { times, entry in
            guard let folderID = Int64(entry.key), let time = entry.value as? Int64 else { return }
            times[folderID] = time
        }
    }

    func save(_ times: [Int64: Int64]) {
        guard !times.isEmpty else {
            defaults.removeObject(forKey: Self.key)
            return
        }
        // Settings only have texts as keys.
        defaults.set(Dictionary(uniqueKeysWithValues: times.map { (String($0), $1) }), forKey: Self.key)
    }
}
