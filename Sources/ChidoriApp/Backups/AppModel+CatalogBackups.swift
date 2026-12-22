import Foundation
import ChidoriServices

/// Why the chosen folder can't be the backup folder.
enum BackupFolderActionError: Equatable, Sendable {
    case notOnNAS
    case insideLibrary
    case wholeShare
    case notMounted
    case failed

    init(_ error: any Error) {
        self = switch error {
        case BackupFolderError.onThisMac, FolderLocationError.unsupportedVolume: .notOnNAS
        case BackupFolderError.insideLibrary: .insideLibrary
        case FolderLocationError.volumeRootSelected: .wholeShare
        case FolderLocationError.volumeNotMounted: .notMounted
        default: .failed
        }
    }

    var userMessage: String {
        switch self {
        case .notOnNAS:
            "That folder isn't on the NAS. A backup on this Mac's own disk would be lost together with the catalog. Choose a folder on an SMB share."
        case .insideLibrary:
            "That folder is inside your photo library, so backups would be indexed. Choose a folder outside it."
        case .wholeShare:
            "Choose a folder inside the share, not the share itself."
        case .notMounted:
            "The share with that folder isn't connected. Connect it in Finder, then choose the folder again."
        case .failed:
            "That folder can't be used for backups. Choose it again or choose another one."
        }
    }
}

/// Daily and manual catalog backups.
extension AppModel {
    /// Whether this is a build that backs up its catalog. Also true while the
    /// catalog is still opening.
    var backsUpCatalog: Bool {
        if case .ready(let environment) = phase {
            return environment.catalogBackups != nil
        }
        return true
    }

    /// What the status bar says about backups, or nil if nothing needs attention.
    /// Without a library there is nothing to back up.
    var catalogBackupNotice: String? {
        guard hasLibrary else {
            return nil
        }
        return backupFolderError?.userMessage ?? catalogBackupStatus.flatMap(CatalogBackupText.notice)
    }

    var hasLibrary: Bool {
        if case .ready = libraryState { true } else { false }
    }

    /// Asks for the backup folder and makes the first backup there. A folder that
    /// can't be used changes nothing, and neither does canceling.
    func chooseBackupFolder() async {
        guard let environment, let backups = environment.catalogBackups,
              let path = folderPicker.chooseBackupFolder()?.path else {
            return
        }
        backupFolderError = nil
        do {
            // Looking up the volume can block on a slow NAS.
            let folder = try await Task.detached(priority: .userInitiated) {
                try environment.folderLocationResolver.location(forFolderAtPath: path)
            }.value
            try await backups.setFolder(folder)
        } catch {
            backupFolderError = BackupFolderActionError(error)
            return
        }
        catalogBackupStatus = await backups.status()
        if await backups.isBackupDue() {
            await backUpCatalog()
        }
    }

    /// Makes a backup whenever one is due, while the library window is open. It
    /// waits a moment after launch, so that the first photos appear sooner.
    ///
    /// The checks are frequent because each one is cheap, and because a missed
    /// backup should be made soon after the NAS is back.
    func runScheduledCatalogBackups() async {
        var delay = catalogBackupLaunchDelay
        while true {
            do {
                try await Task.sleep(for: delay)
            } catch {
                return // The window was closed.
            }
            delay = catalogBackupCheckInterval
            if let backups = environment?.catalogBackups, await backups.isBackupDue() {
                await backUpCatalog()
            }
            // Also after a check without a backup, because the last one gets older.
            await refreshCatalogBackupStatus()
        }
    }

    /// Makes a backup now, unless one is already being made.
    func backUpCatalog() async {
        guard !isBackingUpCatalog, let backups = environment?.catalogBackups else {
            return
        }
        isBackingUpCatalog = true
        // A task of its own, so that closing the window doesn't cancel a backup
        // that has already started.
        await Task { await backups.backUp() }.value
        catalogBackupStatus = await backups.status()
        isBackingUpCatalog = false
    }

    /// Back Up Now. Returns what VoiceOver says afterwards, because its user
    /// wouldn't notice otherwise that it worked, or nil for nothing.
    func backUpCatalogNow() async -> String? {
        await backUpCatalog()
        guard let status = catalogBackupStatus else {
            return nil
        }
        return status.failure.map { CatalogBackupText.failureText($0, status) } ?? "The catalog is backed up."
    }

    func refreshCatalogBackupStatus() async {
        guard let backups = environment?.catalogBackups else {
            return
        }
        let status = await backups.status()
        // Assigning an equal value would still update the views.
        if status != catalogBackupStatus {
            catalogBackupStatus = status
        }
    }
}
