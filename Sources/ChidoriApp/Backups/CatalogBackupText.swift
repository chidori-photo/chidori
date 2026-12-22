import Foundation
import ChidoriServices

/// Everything the window says about catalog backups.
enum CatalogBackupText {
    static func lastBackup(_ status: CatalogBackupStatus) -> String {
        status.lastBackup.map(dateText) ?? "None yet"
    }

    /// The line in the status bar, or nil if nothing needs attention.
    ///
    /// A NAS that is only away for a while is normal, so that alone says nothing
    /// until a backup is overdue.
    static func notice(_ status: CatalogBackupStatus) -> String? {
        let advice = status.failure.map { " " + self.advice(for: $0) } ?? ""
        if status.isOverdue {
            let age = status.lastBackup.map { "The last backup of your catalog is from \(dateText($0))." }
                ?? "Your catalog has never been backed up."
            return age + advice
        }
        guard let failure = status.failure, failure != .notConnected else {
            return nil
        }
        return failureText(failure)
    }

    static func failureText(_ failure: CatalogBackupError) -> String {
        "The catalog couldn't be backed up. " + advice(for: failure)
    }

    /// What went wrong, and what to do about it.
    static func advice(for failure: CatalogBackupError) -> String {
        switch failure {
        case .notConnected:
            "The NAS isn't connected. Connect it in Finder, then back up again. The daily backup is made on its own once the NAS is back."
        case .tookTooLong:
            "The NAS took too long to answer. Wait until it is less busy, then try again."
        case .noPermission:
            "chidori has no permission to write to “\(backupFolderName)” at the top of the NAS volume. Change its permissions on the NAS, then try again."
        case .nasFull:
            "There isn't enough space on the NAS. Free some space, then try again."
        case .nasFailed:
            "“\(backupFolderName)” at the top of the NAS volume can't be used. Check it in Finder, then try again."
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
