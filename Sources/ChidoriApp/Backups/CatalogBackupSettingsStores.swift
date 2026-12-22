import Foundation
import ChidoriDomain
import ChidoriServices

/// Remembers the backup folder and history in the app's settings.
///
/// The folder is stored as its volume and the path on it, because the mount path
/// can change (decision 0013).
///
/// `UserDefaults` is thread-safe but isn't marked `Sendable`, hence the
/// `@unchecked`.
struct UserDefaultsCatalogBackupSettingsStore: CatalogBackupSettingsStore, @unchecked Sendable {
    static let folderKey = "catalogBackupFolder"
    static let lastBackupKey = "catalogBackupLastTime"
    static let folderChosenKey = "catalogBackupFolderChosen"
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func loadFolder() -> FolderLocation? {
        nil // Not implemented yet.
    }

    func saveFolder(_ folder: FolderLocation) {
        // Not implemented yet.
    }

    func loadHistory() -> CatalogBackupHistory {
        CatalogBackupHistory(
            lastBackup: defaults.object(forKey: Self.lastBackupKey) as? Date,
            folderChosen: defaults.object(forKey: Self.folderChosenKey) as? Date
        )
    }

    func saveHistory(_ history: CatalogBackupHistory) {
        // Setting nil removes the value.
        defaults.set(history.lastBackup, forKey: Self.lastBackupKey)
        defaults.set(history.folderChosen, forKey: Self.folderChosenKey)
    }
}

/// Keeps the backup folder and history in memory, for tests and previews.
final class EphemeralCatalogBackupSettingsStore: CatalogBackupSettingsStore, @unchecked Sendable {
    private let lock = NSLock()
    private var folder: FolderLocation?
    private var history = CatalogBackupHistory()

    func loadFolder() -> FolderLocation? { lock.withLock { folder } }
    func saveFolder(_ folder: FolderLocation) { lock.withLock { self.folder = folder } }
    func loadHistory() -> CatalogBackupHistory { lock.withLock { history } }
    func saveHistory(_ history: CatalogBackupHistory) { lock.withLock { self.history = history } }
}
