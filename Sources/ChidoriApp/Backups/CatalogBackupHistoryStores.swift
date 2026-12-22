import Foundation
import ChidoriDomain
import ChidoriServices

/// Remembers the backup history in the app's settings.
///
/// `UserDefaults` is thread-safe but isn't marked `Sendable`, hence the
/// `@unchecked`.
struct UserDefaultsCatalogBackupHistoryStore: CatalogBackupHistoryStore, @unchecked Sendable {
    static let lastBackupKey = "catalogBackupLastTime"
    static let firstUseKey = "catalogBackupFirstUse"
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func load() -> CatalogBackupHistory {
        CatalogBackupHistory(
            lastBackup: defaults.object(forKey: Self.lastBackupKey) as? Date,
            firstUse: defaults.object(forKey: Self.firstUseKey) as? Date
        )
    }

    func save(_ history: CatalogBackupHistory) {
        // Setting nil removes the value.
        defaults.set(history.lastBackup, forKey: Self.lastBackupKey)
        defaults.set(history.firstUse, forKey: Self.firstUseKey)
    }
}

/// Keeps the backup history in memory, for tests and previews.
final class EphemeralCatalogBackupHistoryStore: CatalogBackupHistoryStore, @unchecked Sendable {
    private let lock = NSLock()
    private var history: CatalogBackupHistory

    init(_ history: CatalogBackupHistory = CatalogBackupHistory()) {
        self.history = history
    }

    func load() -> CatalogBackupHistory {
        lock.withLock { history }
    }

    func save(_ history: CatalogBackupHistory) {
        lock.withLock { self.history = history }
    }
}
