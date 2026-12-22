import Foundation
import ChidoriServices

/// Everything the window says about catalog backups.
enum CatalogBackupText {
    static let noFolder = "Your labels aren't backed up yet. Choose a folder on the NAS for the backups."
    static let backedUp = "The catalog is backed up."
    static let catalogNotOpen = "The catalog isn't open yet."
    static let catalogNotOpened = "The catalog couldn't be opened, so it isn't backed up."
    static let developmentBuild = "A development build doesn't back up its catalog."

    /// The folder as `server/share/folder`.
    static func folder(_ folder: FolderLocation) -> String {
        "\(folder.volumeIdentity.displayName)/\(folder.relativePath.displayPath)"
    }

    static func lastBackup(_ status: CatalogBackupStatus) -> String {
        status.lastBackup.map(dateText) ?? "None yet"
    }

    /// The message above the photos, or nil if nothing needs attention.
    ///
    /// A NAS that is only away for a while is normal, so that alone says nothing
    /// until a backup is overdue.
    static func notice(_ status: CatalogBackupStatus) -> String? {
        guard status.folder != nil else {
            return noFolder
        }
        if status.isOverdue {
            let age = status.lastBackup.map { "The last backup of your catalog is from \(dateText($0))." }
                ?? "Your catalog has not been backed up to the chosen folder yet."
            return status.failure.map { "\(age) \(advice(for: $0, status))" } ?? age
        }
        guard let failure = status.failure, failure != .notConnected else {
            return nil
        }
        return failureText(failure, status)
    }

    static func failureText(_ failure: CatalogBackupError, _ status: CatalogBackupStatus) -> String {
        "The catalog couldn't be backed up. " + advice(for: failure, status)
    }

    /// What went wrong, and what to do about it.
    private static func advice(for failure: CatalogBackupError, _ status: CatalogBackupStatus) -> String {
        let folder = status.folder.map { "“\(self.folder($0))”" } ?? "the backup folder"
        let share = status.folder.map { "“\($0.volumeIdentity.displayName)”" } ?? "with the backup folder"
        return switch failure {
        case .notConnected:
            "The NAS share \(share) isn't connected. Connect it in Finder, then back up again, or choose another folder. The daily backup is made on its own once the share is back."
        case .folderMissing:
            "The NAS share \(share) is connected, but \(folder) isn't there. It may have been renamed, moved or deleted. Put it back or choose another folder."
        case .folderInsideLibrary:
            "\(folder) is inside your photo library now, so backups would be indexed. Choose another folder."
        case .tookTooLong:
            "The NAS took too long to answer. Wait until it is less busy, then try again."
        case .noPermission:
            "chidori has no permission to use \(folder). Change its permissions on the NAS, then try again."
        case .nasFull:
            "There isn't enough space on the NAS. Free some space, then try again."
        case .nasFailed:
            "\(folder) can't be used. Check it in Finder, then try again."
        case .copyDamaged:
            "The copy on the NAS was damaged, so it wasn't kept. Try again. If this happens again, check the network and the disks of the NAS."
        case .macFull:
            "There isn't enough space on this Mac to prepare the backup. Free some space, then try again."
        case .catalogNotCopied:
            "The catalog couldn't be copied on this Mac. Reopen chidori, then try again."
        case .catalogDamaged:
            "The catalog is damaged. Keep the earlier backups and restore the newest one."
        }
    }

    private static func dateText(_ date: Date) -> String {
        date.formatted(date: .abbreviated, time: .shortened)
    }
}
