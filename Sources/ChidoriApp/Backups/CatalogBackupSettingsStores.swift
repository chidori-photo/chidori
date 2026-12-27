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
    static let iCloudTurnedOnKey = "catalogBackupICloudTurnedOn"
    static let iCloudLastCopyKey = "catalogBackupICloudLastTime"
    static let iCloudWaitingSinceKey = "catalogBackupICloudWaitingSince"
    static let iCloudLastUploadedKey = "catalogBackupICloudLastUploaded"
    static let damagedCatalogKey = "damagedCatalogFile"
    static let hadLibraryKey = "catalogHadLibrary"
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func loadFolder() -> FolderLocation? {
        guard let stored = defaults.object(forKey: Self.folderKey) as? [String: String],
              // The name of an SMB volume is "server/share".
              let volume = stored["volume"]?.split(separator: "/"), volume.count == 2,
              let identity = VolumeIdentity(networkServer: String(volume[0]), share: String(volume[1])),
              let path = try? stored["path"].map(RelativePath.init) else {
            return nil
        }
        return FolderLocation(volumeIdentity: identity, relativePath: path)
    }

    func saveFolder(_ folder: FolderLocation) {
        defaults.set(
            [
                "volume": folder.volumeIdentity.displayName,
                "path": folder.relativePath.displayPath,
            ],
            forKey: Self.folderKey
        )
    }

    func loadIsFolderOff() -> Bool { false }
    func saveIsFolderOff(_ isOff: Bool) {}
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

    func loadDamagedCatalog() -> UInt64? { defaults.object(forKey: Self.damagedCatalogKey) as? UInt64 }
    func saveDamagedCatalog(_ fileID: UInt64?) { defaults.set(fileID, forKey: Self.damagedCatalogKey) }
    func loadHadLibrary() -> Bool { defaults.object(forKey: Self.hadLibraryKey) as? Bool ?? false }
    func saveHadLibrary() { defaults.set(true, forKey: Self.hadLibraryKey) }

    func loadICloudCopies() -> ICloudCopyHistory {
        ICloudCopyHistory(
            turnedOn: defaults.object(forKey: Self.iCloudTurnedOnKey) as? Date,
            lastCopy: defaults.object(forKey: Self.iCloudLastCopyKey) as? Date,
            lastUploaded: defaults.object(forKey: Self.iCloudLastUploadedKey) as? Date,
            waitingSince: defaults.object(forKey: Self.iCloudWaitingSinceKey) as? Date
        )
    }

    func saveICloudCopies(_ history: ICloudCopyHistory) {
        defaults.set(history.turnedOn, forKey: Self.iCloudTurnedOnKey)
        defaults.set(history.lastCopy, forKey: Self.iCloudLastCopyKey)
        defaults.set(history.lastUploaded, forKey: Self.iCloudLastUploadedKey)
        defaults.set(history.waitingSince, forKey: Self.iCloudWaitingSinceKey)
    }
}

/// Keeps the backup folder and history in memory, for tests and previews.
final class EphemeralCatalogBackupSettingsStore: CatalogBackupSettingsStore, @unchecked Sendable {
    private let lock = NSLock()
    private var folder: FolderLocation?
    private var history = CatalogBackupHistory()
    private var iCloudCopies = ICloudCopyHistory()
    private var damagedCatalog: UInt64?
    private var hadLibrary = false

    func loadFolder() -> FolderLocation? { lock.withLock { folder } }
    func saveFolder(_ folder: FolderLocation) { lock.withLock { self.folder = folder } }
    func loadIsFolderOff() -> Bool { false }
    func saveIsFolderOff(_ isOff: Bool) {}
    func loadHistory() -> CatalogBackupHistory { lock.withLock { history } }
    func saveHistory(_ history: CatalogBackupHistory) { lock.withLock { self.history = history } }
    func loadICloudCopies() -> ICloudCopyHistory { lock.withLock { iCloudCopies } }
    func saveICloudCopies(_ history: ICloudCopyHistory) { lock.withLock { iCloudCopies = history } }
    func loadDamagedCatalog() -> UInt64? { lock.withLock { damagedCatalog } }
    func saveDamagedCatalog(_ fileID: UInt64?) { lock.withLock { damagedCatalog = fileID } }
    func loadHadLibrary() -> Bool { lock.withLock { hadLibrary } }
    func saveHadLibrary() { lock.withLock { hadLibrary = true } }
}
