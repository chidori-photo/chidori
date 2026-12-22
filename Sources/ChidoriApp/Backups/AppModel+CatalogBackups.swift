import Foundation
import ChidoriServices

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
    var catalogBackupNotice: String? {
        catalogBackupStatus.flatMap(CatalogBackupText.notice)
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
