import Foundation
import ChidoriServices

/// Everything the window says about catalog backups.
enum CatalogBackupText {
    static let noFolder = "Your labels aren't backed up yet. Choose a folder on the NAS for the backups."
    static let noFolderButICloud = "Your labels are only copied to iCloud Drive. Choose a folder on the NAS for the backups too."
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

    /// The message above the photos about both places, or nil if nothing needs
    /// attention.
    static func notice(_ status: CatalogBackupStatus) -> String? {
        status.isCatalogDamaged ? damaged(status) : joined(problems(status))
    }

    /// What needs attention in either place while the catalog is fine.
    static func problems(_ status: CatalogBackupStatus) -> [String] {
        [folderNotice(status), iCloudNotice(status.iCloud)].compactMap(\.self)
    }

    /// Why the newest backup failed in either place, or nil if it didn't.
    static func failures(_ status: CatalogBackupStatus) -> String? {
        status.isCatalogDamaged
            ? damaged(status)
            : joined([status.failure.map { failureText($0, status) }, status.iCloud.failure.map(iCloudFailureText)])
    }

    private static func joined(_ texts: [String?]) -> String? {
        let texts = texts.compactMap(\.self)
        return texts.isEmpty ? nil : texts.joined(separator: " ")
    }

    /// A NAS that is only away for a while is normal, so that alone says nothing
    /// until a backup is overdue.
    private static func folderNotice(_ status: CatalogBackupStatus) -> String? {
        guard status.folder != nil else {
            return status.iCloud.isOn ? noFolderButICloud : noFolder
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
            damaged(status)
        }
    }

    // MARK: - Restoring

    /// The steps are there and not in the app, because chidori has to be quit for them.
    static let restoreSteps = URL(
        string: "https://github.com/chidori-photo/chidori/blob/main/docs/RELEASING.md#restore-a-backup-from-the-nas"
    )!

    /// Said once for both places, because neither gets a backup of a damaged catalog.
    static func damaged(_ status: CatalogBackupStatus) -> String {
        "The catalog is damaged. Restore the newest backup before you go on, because it won't have what you add now."
            + (newestBackup(status).map { " chidori made it on \(dateText($0))." } ?? "")
    }

    /// Why chidori can't start. If the catalog is gone, also what to do about it, with the time
    /// of the newest backup if it is known.
    static func startupMessage(_ error: AppStartupError, _ status: CatalogBackupStatus?) -> String {
        guard error.isCatalogGone else {
            return error.userMessage
        }
        guard let newest = status.flatMap(newestBackup) else {
            return "\(error.userMessage) If you have a backup, restore it to get them back."
        }
        return "\(error.userMessage) Restore the newest backup to get them back. chidori made it on \(dateText(newest))."
    }

    /// Next to the button that does it.
    static let startingAnew = "Or start with a new catalog without labels and keywords, and choose your photo library. Nothing is deleted: anything left of an earlier catalog is moved to a folder beside the new one."

    private static func newestBackup(_ status: CatalogBackupStatus) -> Date? {
        [status.lastBackup, status.iCloud.lastCopy].compactMap(\.self).max()
    }

    /// Why Finder doesn't show the newest backup, or may not, or nil if it does. In the past
    /// tense, because it stays while the user mounts the volume.
    static func notShown(_ newest: NewestBackup, _ status: CatalogBackupStatus) -> String? {
        let iCloud = newest.mayMissICloudCopy
            ? "iCloud Drive couldn't be read. A newer copy can be in its folder “Chidori Backups”." : nil
        guard let problem = newest.folderProblem, let location = status.folder else {
            return iCloud ?? (newest.path == nil ? "No backup was found." : nil)
        }
        let volume = "The volume “\(location.volumeIdentity.displayName)” with the backups"
        let folder = "“\(folder(location))”"
        let (reason, advice): (String, String?) = switch problem {
        case .notConnected: ("\(volume) wasn't mounted.", "Mount it in Finder, then try again.")
        case .tookTooLong: ("\(volume) didn't answer.", "Try again later.")
        case .folderMissing: ("\(folder) wasn't there. It may have been renamed, moved or deleted.", nil)
        case .noPermission: ("chidori has no permission to open \(folder).", "Open it in Finder yourself.")
        default: ("\(folder) couldn't be read.", "Check it in Finder.")
        }
        guard newest.path != nil else {
            return joined([reason, advice, iCloud])
        }
        return "\(reason) Finder shows the newest copy in iCloud Drive instead, but "
            + (problem == .folderMissing ? "the folder" : "the volume") + " can have a newer one."
    }

    // MARK: - iCloud Drive

    static func lastICloudCopy(_ status: ICloudCopyStatus) -> String {
        guard let lastCopy = status.lastCopy.map(dateText) else {
            return "None yet"
        }
        return switch status.upload {
        case .done: "\(lastCopy), uploaded"
        case .waiting, .iCloudFull, .failed: "\(lastCopy), not uploaded yet"
        case nil: lastCopy
        }
    }

    /// Why copies don't reach iCloud, or nil if nothing is wrong. A Mac that is
    /// only offline for a while is normal.
    static func iCloudProblem(_ status: ICloudCopyStatus) -> String? {
        if let failure = status.failure {
            return iCloudFailureText(failure)
        }
        return switch status.upload {
        case .iCloudFull:
            "The copy of your catalog can't be uploaded, because your iCloud storage is full. Free some space in iCloud. macOS then uploads it on its own."
        case .failed:
            "macOS couldn't upload the copy of your catalog to iCloud. Check the folder “Chidori Backups” in iCloud Drive in Finder."
        case .done, .waiting, nil:
            nil
        }
    }

    private static func iCloudNotice(_ status: ICloudCopyStatus) -> String? {
        guard status.isOverdue else {
            return iCloudProblem(status)
        }
        let age = status.lastUploaded.map { "The last copy of your catalog in iCloud is from \(dateText($0))." }
            ?? "No copy of your catalog has been uploaded to iCloud yet."
        return "\(age) \(iCloudProblem(status) ?? "Check in Finder whether iCloud Drive is up to date.")"
    }

    private static func iCloudFailureText(_ failure: ICloudCopyError) -> String {
        let advice = switch failure {
        case .unavailable:
            "iCloud Drive is off on this Mac. Turn it on in System Settings, or turn off the copies in chidori's Settings."
        case .noPermission:
            "chidori has no permission to use it. Allow it in System Settings > Privacy & Security, then back up again."
        case .macFull:
            "There isn't enough space on this Mac. Free some space, then try again."
        case .catalog(.catalogDamaged):
            "The catalog is damaged."
        case .catalog:
            "The catalog couldn't be read on this Mac. Reopen chidori, then try again."
        case .failed:
            "Check the folder “Chidori Backups” in iCloud Drive in Finder, then try again."
        }
        return "The catalog couldn't be copied to iCloud Drive. " + advice
    }

    private static func dateText(_ date: Date) -> String {
        date.formatted(date: .abbreviated, time: .shortened)
    }
}
