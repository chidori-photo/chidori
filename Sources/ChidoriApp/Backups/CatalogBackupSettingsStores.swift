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
    /// `timeLeftWhileOff`, and nothing while the folder is on. Beside the folder and not in its
    /// place, so that an earlier version of chidori, which has no switch, still finds the folder
    /// and backs up there.
    static let folderOffKey = "catalogBackupFolderOff"
    static let lastBackupKey = "catalogBackupLastTime"
    static let durationKey = "catalogBackupLastDuration"
    static let folderChosenKey = "catalogBackupFolderChosen"
    static let iCloudTurnedOnKey = "catalogBackupICloudTurnedOn"
    static let iCloudLastCopyKey = "catalogBackupICloudLastTime"
    static let iCloudDurationKey = "catalogBackupICloudLastDuration"
    static let iCloudWaitingSinceKey = "catalogBackupICloudWaitingSince"
    static let iCloudLastUploadedKey = "catalogBackupICloudLastUploaded"
    /// The same for iCloud Drive, which is off without a time under `iCloudTurnedOnKey`.
    static let iCloudOffKey = "catalogBackupICloudOff"
    static let damagedCatalogKey = "damagedCatalogFile"
    static let hadLibraryKey = "catalogHadLibrary"
    static let workKey = "catalogWork"
    static let workAtBackupKey = "catalogBackupLastWork"
    static let workAtICloudCopyKey = "catalogBackupICloudLastWork"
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

    /// The duration is stored with the time of its backup. An earlier version of chidori doesn't
    /// know it, and would leave the one of an older backup beside the time of a new one.
    private func loadTimes(
        _ key: String, of backup: Date?
    ) -> (duration: TimeInterval?, steps: [CatalogBackupStep: TimeInterval]) {
        guard let backup, let stored = defaults.object(forKey: key) as? [String: Any],
              stored["backup"] as? Date == backup else {
            return (nil, [:])
        }
        let steps = (stored["steps"] as? [String: TimeInterval] ?? [:]).compactMap { name, seconds in
            CatalogBackupStep(rawValue: name).map { ($0, seconds) }
        }
        return (stored["seconds"] as? TimeInterval, Dictionary(uniqueKeysWithValues: steps))
    }

    private func saveTimes(
        _ duration: TimeInterval?, steps: [CatalogBackupStep: TimeInterval] = [:], _ key: String, of backup: Date?
    ) {
        var stored: [String: Any]?
        if let duration, let backup {
            stored = ["backup": backup, "seconds": duration]
            if !steps.isEmpty {
                stored?["steps"] = Dictionary(uniqueKeysWithValues: steps.map { ($0.rawValue, $1) })
            }
        }
        defaults.set(stored, forKey: key)
    }

    func loadHistory() -> CatalogBackupHistory {
        let lastBackup = defaults.object(forKey: Self.lastBackupKey) as? Date
        let times = loadTimes(Self.durationKey, of: lastBackup)
        return CatalogBackupHistory(
            lastBackup: lastBackup,
            duration: times.duration,
            stepTimes: times.steps,
            folderChosen: defaults.object(forKey: Self.folderChosenKey) as? Date,
            timeLeftWhileOff: defaults.object(forKey: Self.folderOffKey) as? TimeInterval,
            workAtBackup: defaults.integer(forKey: Self.workAtBackupKey)
        )
    }

    // Setting nil removes the value.
    func saveHistory(_ history: CatalogBackupHistory) {
        defaults.set(history.lastBackup, forKey: Self.lastBackupKey)
        saveTimes(history.duration, steps: history.stepTimes, Self.durationKey, of: history.lastBackup)
        defaults.set(history.folderChosen, forKey: Self.folderChosenKey)
        defaults.set(history.timeLeftWhileOff, forKey: Self.folderOffKey)
        defaults.set(history.workAtBackup, forKey: Self.workAtBackupKey)
    }

    func loadDamagedCatalog() -> UInt64? { defaults.object(forKey: Self.damagedCatalogKey) as? UInt64 }
    func saveDamagedCatalog(_ fileID: UInt64?) { defaults.set(fileID, forKey: Self.damagedCatalogKey) }
    func loadHadLibrary() -> Bool { defaults.object(forKey: Self.hadLibraryKey) as? Bool ?? false }
    func saveHadLibrary() { defaults.set(true, forKey: Self.hadLibraryKey) }

    // One value, so that it is always from the same moment.
    func loadWork() -> CatalogWork {
        let stored = defaults.object(forKey: Self.workKey) as? [String: Any]
        return CatalogWork(
            photoCount: stored?["photos"] as? Int ?? 0, lastChange: stored?["changed"] as? Date,
            catalogFileID: stored?["catalog"] as? UInt64)
    }

    func saveWork(_ work: CatalogWork) {
        var stored: [String: Any] = ["photos": work.photoCount]
        stored["changed"] = work.lastChange
        stored["catalog"] = work.catalogFileID
        defaults.set(stored, forKey: Self.workKey)
    }

    func loadICloudCopies() -> ICloudCopyHistory {
        let lastCopy = defaults.object(forKey: Self.iCloudLastCopyKey) as? Date
        return ICloudCopyHistory(
            turnedOn: defaults.object(forKey: Self.iCloudTurnedOnKey) as? Date,
            lastCopy: lastCopy,
            copyDuration: loadTimes(Self.iCloudDurationKey, of: lastCopy).duration,
            lastUploaded: defaults.object(forKey: Self.iCloudLastUploadedKey) as? Date,
            waitingSince: defaults.object(forKey: Self.iCloudWaitingSinceKey) as? Date,
            timeLeftWhileOff: defaults.object(forKey: Self.iCloudOffKey) as? TimeInterval,
            workAtCopy: defaults.integer(forKey: Self.workAtICloudCopyKey)
        )
    }

    func saveICloudCopies(_ history: ICloudCopyHistory) {
        defaults.set(history.turnedOn, forKey: Self.iCloudTurnedOnKey)
        defaults.set(history.lastCopy, forKey: Self.iCloudLastCopyKey)
        saveTimes(history.copyDuration, Self.iCloudDurationKey, of: history.lastCopy)
        defaults.set(history.lastUploaded, forKey: Self.iCloudLastUploadedKey)
        defaults.set(history.waitingSince, forKey: Self.iCloudWaitingSinceKey)
        defaults.set(history.timeLeftWhileOff, forKey: Self.iCloudOffKey)
        defaults.set(history.workAtCopy, forKey: Self.workAtICloudCopyKey)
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
    private var work = CatalogWork()

    func loadFolder() -> FolderLocation? { lock.withLock { folder } }
    func saveFolder(_ folder: FolderLocation) { lock.withLock { self.folder = folder } }
    func loadHistory() -> CatalogBackupHistory { lock.withLock { history } }
    func saveHistory(_ history: CatalogBackupHistory) { lock.withLock { self.history = history } }
    func loadICloudCopies() -> ICloudCopyHistory { lock.withLock { iCloudCopies } }
    func saveICloudCopies(_ history: ICloudCopyHistory) { lock.withLock { iCloudCopies = history } }
    func loadDamagedCatalog() -> UInt64? { lock.withLock { damagedCatalog } }
    func saveDamagedCatalog(_ fileID: UInt64?) { lock.withLock { damagedCatalog = fileID } }
    func loadHadLibrary() -> Bool { lock.withLock { hadLibrary } }
    func saveHadLibrary() { lock.withLock { hadLibrary = true } }
    func loadWork() -> CatalogWork { lock.withLock { work } }
    func saveWork(_ work: CatalogWork) { lock.withLock { self.work = work } }
}
