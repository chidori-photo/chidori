import Foundation
import ChidoriDomain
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
    var isCatalogOpen: Bool {
        if case .ready = phase { true } else { false }
    }

    var couldNotOpenCatalog: Bool {
        if case .failed = phase { true } else { false }
    }

    /// Why Settings has no `catalogBackupStatus` to show.
    var catalogBackupUnavailableReason: String? {
        switch phase {
        case .opening: CatalogBackupText.catalogNotOpen
        case .failed: CatalogBackupText.catalogNotOpened
        case .ready(let environment):
            environment.catalogBackups == nil ? CatalogBackupText.developmentBuild : nil
        }
    }

    /// What the window says about backups, or nil if nothing needs attention.
    /// Without a library there is nothing to back up. A refused folder is shown
    /// beside this, never instead of it (`backupFolderError`).
    var catalogBackupNotice: String? {
        guard hasLibrary, let status = catalogBackupStatus else {
            return nil
        }
        return status.isCatalogDamaged ? damageNotice(status) : CatalogBackupText.notice(status)
    }

    /// The message about a damaged catalog, in the window and in the settings. It also says
    /// why the backups can't be shown.
    ///
    /// - Parameter isInPlaceOfLibrary: Nobody can add anything to the catalog there.
    func damageNotice(_ status: CatalogBackupStatus, isInPlaceOfLibrary: Bool = false) -> String {
        let text = isInPlaceOfLibrary
            ? CatalogBackupText.startupMessage(.catalogDamaged, status) : CatalogBackupText.damaged(status)
        return [text, backupsNotShown].compactMap(\.self).joined(separator: " ")
    }

    /// Whether the window says that the catalog is damaged. It can be too damaged for a library.
    var isCatalogDamaged: Bool { catalogBackupStatus?.isCatalogDamaged == true }

    /// Whether Show Backups in Finder can find any. Without a catalog, the user may never have
    /// said where they are.
    var offersBackupsInFinder: Bool {
        isCatalogOpen || catalogBackupStatus?.mayHaveBackups ?? hadBackupPlaceAtLaunch
    }

    /// Looks for the backups with which the user can replace a catalog that couldn't be opened.
    func findBackups(after error: AppStartupError) async {
        guard error.offersRestoring else {
            return
        }
        let isDamaged = error == .catalogDamaged
        backupsWithoutCatalog = makeBackupsWithoutCatalog(isDamaged)
        catalogBackupStatus = await backupsWithoutCatalog?.status()
            ?? (isDamaged ? CatalogBackupStatus(folder: nil, isCatalogDamaged: true) : nil)
    }

    /// What the window says about backups while the catalog is fine, one text for each place.
    var catalogBackupProblems: [String] { problems(in: catalogBackupStatus) }

    /// The same for VoiceOver (`spokenBackupStatus`).
    var spokenBackupProblems: [String] { problems(in: spokenBackupStatus) }

    /// What VoiceOver knows. While a backup is being made, that is the status from before it: the
    /// windows show at once how each place ends, and VoiceOver says the result at the end. It
    /// would say a problem twice otherwise.
    var spokenBackupStatus: CatalogBackupStatus? {
        isBackingUpCatalog ? newestCatalogBackup?.statusBefore : catalogBackupStatus
    }

    private func problems(in status: CatalogBackupStatus?) -> [String] {
        guard hasLibrary, let status, !status.isCatalogDamaged else {
            return []
        }
        return CatalogBackupText.problems(status)
    }

    var hasLibrary: Bool {
        if case .ready = libraryState { true } else { false }
    }

    /// Asks for the backup folder and makes the first backup there. A folder that
    /// can't be used changes nothing, and neither does canceling.
    func chooseBackupFolder() async {
        // This is about the choice before, which even canceling drops.
        backupFolderError = nil
        guard let environment, let backups = environment.catalogBackups,
              let path = folderPicker.chooseBackupFolder()?.path else {
            return
        }
        do {
            // Looking up the volume can block on a slow NAS.
            let folder = try await Task.detached(priority: .userInitiated) {
                try environment.folderLocationResolver.location(forFolderAtPath: path)
            }.value
            try await backups.setFolder(folder)
            // That was about the folder before.
            backupsNotShown = nil
        } catch {
            backupFolderError = BackupFolderActionError(error)
            return
        }
        catalogBackupStatus = await backups.status()
        // A backup that is running goes to the earlier folder.
        await backUpWhatIsDueAfterTheRunningBackup(backups)
    }

    /// Switches the backups to the chosen folder on, which makes one if it is due, or off.
    /// Without a folder, switching them on asks for one, and canceling leaves them off.
    /// Returns what VoiceOver says if that failed or what stays, or nil for nothing.
    @discardableResult
    func setBacksUpToFolder(_ isOn: Bool) async -> String? {
        guard let backups = environment?.catalogBackups else {
            return nil
        }
        if isOn, await backups.status().folder == nil {
            await chooseBackupFolder()
            return nil
        }
        // The user has dropped that choice.
        backupFolderError = nil
        await backups.setBacksUpToFolder(isOn)
        catalogBackupStatus = await backups.status()
        guard isOn else {
            return CatalogBackupText.folderTurnedOff
        }
        await backUpWhatIsDueAfterTheRunningBackup(backups)
        guard let status = catalogBackupStatus else {
            return nil
        }
        // The same words as in the window's message, so that VoiceOver says them once.
        return status.isCatalogDamaged
            ? MessageKind.danger.spoken(CatalogBackupText.damaged(status))
            : status.failure.map { MessageKind.problem.spoken(CatalogBackupText.failureText($0, status)) }
    }

    /// Turns the copies in iCloud Drive on, which makes one if it is due, or off.
    /// Returns what VoiceOver says if that failed or what stays, or nil for nothing.
    @discardableResult
    func setCopiesBackupsToICloud(_ isOn: Bool) async -> String? {
        guard let backups = environment?.catalogBackups else {
            return nil
        }
        await backups.setCopiesToICloud(isOn)
        catalogBackupStatus = await backups.status()
        guard isOn else {
            return CatalogBackupText.iCloudTurnedOff
        }
        await backUpWhatIsDueAfterTheRunningBackup(backups)
        guard let status = catalogBackupStatus else {
            return nil
        }
        if status.isCatalogDamaged {
            return MessageKind.danger.spoken(CatalogBackupText.damaged(status))
        }
        // The same words as in the window's message, so that VoiceOver says them once. If the
        // catalog can't be copied, that message can be about the folder.
        let catalogFailure = status.failure.flatMap { $0.isAboutCatalog ? CatalogBackupText.failureText($0, status) : nil }
        return (CatalogBackupText.iCloudProblem(status.iCloud) ?? catalogFailure).map(MessageKind.problem.spoken)
    }

    private func backUpWhatIsDueAfterTheRunningBackup(_ backups: CatalogBackups) async {
        _ = await newestCatalogBackup?.task.value
        if await backups.isBackupDue() {
            await backUpCatalog(onlyWhereDue: true)
        } else {
            // Without a new backup, only this finds out whether iCloud Drive can be used, or
            // that none is due because the catalog can't be read.
            await refreshCatalogBackupStatus()
        }
    }

    /// Makes a backup whenever one is due, until its task is canceled. It
    /// waits a moment after launch, so that the first photos appear sooner.
    ///
    /// The checks are frequent because each one is cheap, and because a missed
    /// backup should be made soon after the NAS is back.
    func runScheduledCatalogBackups() async {
        var delay = catalogBackupPauses.afterLaunch
        while true {
            do {
                try await Task.sleep(for: delay)
            } catch {
                return // The task was canceled.
            }
            delay = catalogBackupPauses.betweenChecks
            if let backups = environment?.catalogBackups, await backups.isBackupDue() {
                await backUpCatalog(onlyWhereDue: true)
            }
            // Also after a check without a backup, because the last one gets older.
            await refreshCatalogBackupStatus()
        }
    }

    /// Shows at once what the last check found, if that is damage.
    func showKnownDamage() async {
        if let status = await environment?.catalogBackups?.status(), status.isCatalogDamaged {
            catalogBackupStatus = status
        }
    }

    /// Shows at once that the catalog is damaged, if that is why something the user did didn't work,
    /// or why the boxes in the Keyword List are off. What he adds from then on is lost when he
    /// restores a backup.
    ///
    /// A development build has no backups, and says only what didn't work.
    func noteDamage(in error: any Error) async {
        guard case CatalogError.damaged = error, let backups = environment?.catalogBackups else {
            return
        }
        await backups.noteDamage()
        await show(backups.status())
    }

    /// Why a change to the catalog failed, as the last sentences of a message that says what didn't
    /// work. Shows damage at once.
    ///
    /// For the last `catch` after any change, so that none only says to try again when that can't
    /// help. What only one feature can explain, such as a name that is taken, it says itself.
    func whyNotChanged(_ error: any Error) async -> String {
        await noteDamage(in: error)
        return switch error {
        case CatalogError.macFull: CatalogText.macFull
        case CatalogError.damaged: CatalogText.damaged
        default: CatalogText.tryAgain
        }
    }

    /// Checks the catalog right after the launch, before the user has added much to one that is
    /// damaged. Shows only news about that (`hadBackupPlaceAtLaunch`).
    func checkCatalog() async {
        guard let backups = environment?.catalogBackups else {
            return
        }
        await backups.checkCatalog()
        let status = await backups.status()
        if status.isCatalogDamaged != isCatalogDamaged {
            catalogBackupStatus = status
        }
    }

    /// Makes a backup now, unless one is already being made. Shows how each place ends as soon
    /// as that is known, while the other one can take minutes.
    /// - Parameter onlyWhereDue: Leaves out a place that already has the daily one.
    /// - Returns: Whether every place that is on has a new backup.
    @discardableResult
    func backUpCatalog(onlyWhereDue: Bool = false) async -> Bool {
        guard !isBackingUpCatalog, let backups = environment?.catalogBackups else {
            return false
        }
        isBackingUpCatalog = true
        // A task of its own, so that choosing another folder can wait for it.
        let backup = Task {
            let before = await backups.status().newestBackup
            let isBackedUp = await backups.backUp(onlyWhereDue: onlyWhereDue) { await self.showNews(of: backups, since: before) }
            // Also why no place was tried.
            await showNews(of: backups, since: before)
            isBackingUpCatalog = false
            return isBackedUp
        }
        newestCatalogBackup = CatalogBackupRun(task: backup, statusBefore: catalogBackupStatus)
        return await backup.value
    }

    /// Shows how far the running backup is.
    /// - Parameter newest: When the newest backup was made as this one began.
    private func showNews(of backups: CatalogBackups, since newest: Date?) async {
        let status = await backups.status()
        if status.newestBackup != newest {
            // That was before there was this one.
            backupsNotShown = nil
        }
        show(status)
    }

    /// Back Up Now. Returns what VoiceOver says afterwards, because its user
    /// wouldn't notice otherwise that it worked, or nil for nothing.
    func backUpCatalogNow() async -> String? {
        if await backUpCatalog() {
            // In iCloud Drive alone, it is no backup until macOS has uploaded it.
            return catalogBackupStatus?.isFolderOn == false ? CatalogBackupText.copiedToICloud : CatalogBackupText.backedUp
        }
        // Without a failure, the folder was changed or a place was switched off meanwhile, or
        // another backup is still running.
        return catalogBackupStatus.flatMap { status in
            CatalogBackupText.failures(status).map {
                (status.isCatalogDamaged ? MessageKind.danger : .problem).spoken($0)
            }
        }
    }

    /// Selects the newest backup in Finder, for restoring it. If it can't, or a newer one
    /// may exist, the message about the catalog says why.
    func showBackups() async {
        guard !isLookingForBackups, let backups = environment?.catalogBackups ?? backupsWithoutCatalog else {
            return
        }
        isLookingForBackups = true
        defer { isLookingForBackups = false }
        let newest = await backups.newestBackup()
        backupsNotShown = await CatalogBackupText.notShown(newest, backups.status())
        if let path = newest.path {
            showFileInFinder(path)
        }
    }

    func refreshCatalogBackupStatus() async {
        guard let backups = environment?.catalogBackups ?? backupsWithoutCatalog else {
            return
        }
        // Shown before asking about iCloud, where the answer can take a while.
        await show(backups.status())
        await backups.refreshICloudUploads()
        await show(backups.status())
    }

    /// Call it with a status that was just read, without waiting for anything in between. Then an
    /// older one never replaces a newer one.
    private func show(_ status: CatalogBackupStatus) {
        // Assigning an equal value would still update the views.
        if status != catalogBackupStatus {
            catalogBackupStatus = status
        }
    }

    /// Shows how far the running backup is, about twice a second, until it ends or the task is
    /// canceled. The settings and the details do this while they are open, so nothing is updated
    /// while they aren't. The backup goes on without waiting for anybody who looks.
    /// - Parameter show: Gets nil while nobody can say, and at the end.
    func followBackup(_ show: (CatalogBackupProgress?) -> Void) async {
        guard let backups = environment?.catalogBackups else {
            return // A preview, which shows what it was made with.
        }
        while isBackingUpCatalog {
            let progress = await backups.progress()
            guard !Task.isCancelled else {
                return // Another one follows it already.
            }
            show(progress)
            do {
                try await catalogBackupPauses.betweenProgressChecks()
            } catch {
                return
            }
        }
        show(nil)
    }

    /// Looks every few seconds whether macOS has uploaded the newest copy, until it has or the
    /// task is canceled. The settings do this while they are open. chidori looks because it can't
    /// be sure to be told (decision 0014).
    func followICloudUpload() async {
        while catalogBackupStatus?.iCloud.isWaitingForUpload == true {
            do {
                try await catalogBackupPauses.betweenUploadChecks()
            } catch {
                return // The task was canceled.
            }
            await refreshCatalogBackupStatus()
        }
    }
}
