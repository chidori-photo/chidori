import Foundation
import ChidoriDomain
import ChidoriServices

/// Everything the window says about catalog backups.
enum CatalogBackupText {
    static let noFolder = "Your keywords, color labels and everything else in the catalog aren't backed up yet. Choose a folder on the volume for the backups."
    static let bothOff = "Your keywords, color labels and everything else in the catalog aren't backed up, because both backups are off in Settings. Turn on at least one."
    static let backedUp = "The catalog is backed up."
    static let copiedToICloud = "The catalog is copied to iCloud Drive. macOS uploads the copy by itself."
    static let catalogNotOpen = "The catalog isn't open yet."
    static let catalogNotOpened = "The catalog couldn't be opened, so it isn't backed up."
    static let developmentBuild = "A development build doesn't back up its catalog."
    static let folderTurnedOff = "Backups that are already in the folder stay."
    static let iCloudTurnedOff = "Copies that are already in iCloud Drive stay."

    /// The folder as `server/share/folder`.
    static func folder(_ folder: FolderLocation) -> String {
        "\(folder.volumeIdentity.displayName)/\(folder.relativePath.displayPath)"
    }

    static func lastBackup(_ status: CatalogBackupStatus, now: Date) -> String {
        status.lastBackup.map { rowText($0, now: now) } ?? "None yet"
    }

    /// The last line about the library in the details: when the newest backup was made in a place
    /// that is on, or if none is, in any. Nil if a problem above it says that already.
    /// - Parameter now: Nil for the full date.
    static func lastBackupLine(_ status: CatalogBackupStatus, now: Date?) -> String? {
        guard !status.isCatalogDamaged, !status.isOverdue, !status.iCloud.isOverdue else {
            return nil
        }
        // A copy that is only on this Mac would be lost with it (decision 0014).
        let dates = [
            status.isFolderOn || !status.hasPlace ? status.lastBackup : nil,
            status.iCloud.isOn || !status.hasPlace ? status.iCloud.lastUploaded : nil,
        ].compactMap(\.self)
        let last = "Last backup: \(dates.max().map { dateText($0, now: now) } ?? "none yet")"
        return status.hasPlace || !status.mayHaveBackups ? last : "Backups are off. \(last)"
    }

    /// How long making a backup took, such as "4 min, 12 sec".
    static func duration(_ seconds: TimeInterval) -> String {
        seconds < 1 ? "Less than a second" : Duration.seconds(seconds.rounded()).formatted(
            .units(allowed: [.hours, .minutes, .seconds], width: .abbreviated, maximumUnitCount: 2))
    }

    /// The same for iCloud Drive, where the backup isn't finished with that.
    static func iCloudDuration(_ seconds: TimeInterval) -> String {
        "\(duration(seconds)), without the upload"
    }

    /// While nobody can say how far it is.
    static let backingUp = "Backing up the catalog"

    /// What the running backup does now, and about how long it still takes.
    static func progress(_ progress: CatalogBackupProgress) -> String {
        [step(progress.step), progress.timeLeft.map(timeLeft)].compactMap(\.self).joined(separator: " · ")
    }

    /// The same for VoiceOver, for which the bar is a number.
    static func spokenProgress(_ progress: CatalogBackupProgress) -> String {
        [step(progress.step), "\(progress.percent) percent", progress.timeLeft.map(timeLeft)]
            .compactMap(\.self).joined(separator: ", ")
    }

    private static func step(_ step: CatalogBackupStep) -> String {
        switch step {
        case .preparing: "Preparing the backup"
        case .sending: "Sending to the NAS"
        case .readingBack: "Checking the backup"
        case .copyingToICloud: "Copying to iCloud Drive"
        }
    }

    private static func timeLeft(_ time: TimeLeft) -> String {
        switch time.minutes {
        case 0: "Less than a minute left"
        case 1: "About 1 minute left"
        case ..<60: "About \(time.minutes) minutes left"
        case ..<120: "About 1 hour left"
        default: "About \(time.minutes / 60) hours left"
        }
    }

    /// The day of a backup in the words of the last days, or nil if it is too long ago for them.
    /// One from the future was made while the Mac's clock was wrong.
    static func relativeDate(_ date: Date, now: Date, calendar: Calendar = .current) -> String? {
        let start = calendar.startOfDay(for: date)
        guard date <= now,
              let days = calendar.dateComponents([.day], from: start, to: calendar.startOfDay(for: now)).day else {
            return nil
        }
        let time = date.formatted(date: .omitted, time: .shortened)
        return switch days {
        case 0: "today at \(time)"
        case 1: "yesterday at \(time)"
        case 2...6: "\(days) days ago"
        default: nil
        }
    }

    /// The line with which the backup part of the settings begins, about every place that is on. A
    /// damaged catalog has a message of its own instead.
    /// - Parameter now: Nil for full dates.
    static func settingsStatus(_ status: CatalogBackupStatus, now: Date?) -> (kind: MessageKind, text: String) {
        let problems = problems(status, now: now)
        // The window says this only once a backup is overdue. Here it explains why there is no
        // new one.
        if status.failure == .notConnected, !status.isOverdue {
            let away = failureText(.notConnected, status)
            return problems.isEmpty ? (.volumeAway, away) : (.problem, ([away] + problems).joined(separator: " "))
        }
        guard problems.isEmpty else {
            return (.problem, problems.joined(separator: " "))
        }
        var dates: [Date] = []
        var missing: [String] = []
        var expected: [String] = []
        if status.isFolderOn {
            if let date = status.lastBackup { dates.append(date) } else { missing.append("in the folder") }
        }
        if status.iCloud.isOn {
            // A copy that is only on this Mac would be lost with it (decision 0014).
            if let date = status.iCloud.lastUploaded {
                dates.append(date)
            } else if status.iCloud.lastCopy == nil {
                missing.append("in iCloud Drive")
            } else {
                expected.append("The copy in iCloud Drive isn't uploaded yet. macOS does that by itself.")
            }
        }
        if !missing.isEmpty {
            expected.insert("There is no backup \(missing.joined(separator: " or ")) yet. chidori makes one by itself.", at: 0)
        }
        // The older one, because what was added after it isn't in both places.
        guard expected.isEmpty, let date = dates.min() else {
            return (.waiting, expected.joined(separator: " "))
        }
        return (.done, "Backed up \(now.flatMap { relativeDate(date, now: $0) } ?? "on \(dateText(date))")")
    }

    /// The message about both places, or nil if nothing needs attention. It is in the details,
    /// and above the photos if the catalog is damaged.
    /// If the user asked for the backup that failed, every reason counts.
    static func notice(_ status: CatalogBackupStatus) -> String? {
        status.isCatalogDamaged ? damaged(status) : joined(problems(status, wasAskedFor: status.wasFailureAskedFor))
    }

    /// What needs attention while the catalog is fine: in each place that is on, or that none is.
    /// - Parameter now: Nil for full dates. The window has those, because VoiceOver would say a
    ///   message again whenever "4 days ago" became "5 days ago".
    /// - Parameter wasAskedFor: Whether every reason counts, also a NAS that is only away.
    static func problems(_ status: CatalogBackupStatus, now: Date? = nil, wasAskedFor: Bool = false) -> [String] {
        guard status.hasPlace else {
            return [status.mayHaveBackups ? bothOff : noFolder]
        }
        return [folderNotice(status, now: now, wasAskedFor: wasAskedFor), iCloudNotice(status.iCloud, now: now)]
            .compactMap(\.self)
    }

    /// The part of `problems` that this text gives the reason for. If a backup is overdue, the
    /// rest of the words differ.
    static func problems(_ status: CatalogBackupStatus, saidIn text: String) -> [String] {
        [
            (status.failure.map { advice(for: $0, status) }, folderNotice(status, now: nil)),
            (iCloudProblem(status.iCloud), iCloudNotice(status.iCloud, now: nil)),
        ].compactMap { reason, notice in reason.map(text.contains) == true ? notice : nil }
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
    /// until a backup is overdue. A folder that is off has neither a failure nor an overdue backup.
    private static func folderNotice(_ status: CatalogBackupStatus, now: Date?, wasAskedFor: Bool = false) -> String? {
        if status.isOverdue {
            let age = status.lastBackup.map { "The last backup of your catalog in the folder is from \(dateText($0, now: now))." }
                ?? "Your catalog has not been backed up to the chosen folder yet."
            return status.failure.map { "\(age) \(advice(for: $0, status))" } ?? age
        }
        guard let failure = status.failure, wasAskedFor || failure != .notConnected else {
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

    /// Said once for both places, because neither gets a backup of a damaged catalog. Without a
    /// library, the window has `startupMessage` instead.
    static func damaged(_ status: CatalogBackupStatus) -> String {
        "The catalog is damaged. Restore the newest backup before you go on, because it won't have what you add now."
            + (status.newestBackup.map { " chidori made it on \(dateText($0))." } ?? "")
    }

    /// Why chidori can't start. If a backup brings back what was in the catalog, also that, with the
    /// time of the newest one if it is known.
    static func startupMessage(_ error: AppStartupError, _ status: CatalogBackupStatus?) -> String {
        let lost: String
        switch error {
        case .catalogMissing, .catalogEmpty: lost = "them"
        case .catalogDamaged: lost = "your labels and keywords"
        default: return error.userMessage
        }
        guard let newest = status?.newestBackup else {
            return "\(error.userMessage) If you have a backup, restore it to get \(lost) back."
        }
        return "\(error.userMessage) Restore the newest backup to get \(lost) back. chidori made it on \(dateText(newest))."
    }

    /// Next to the button that does it.
    static let startingAnew = "Or start with a new catalog without labels and keywords, and choose your photo library. Nothing is deleted: anything left of an earlier catalog is moved to a folder beside the new one."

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

    static func lastICloudCopy(_ status: ICloudCopyStatus, now: Date) -> String {
        guard let lastCopy = status.lastCopy.map({ rowText($0, now: now) }) else {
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

    private static func iCloudNotice(_ status: ICloudCopyStatus, now: Date?) -> String? {
        guard status.isOverdue else {
            return iCloudProblem(status)
        }
        let age = status.lastUploaded.map { "The last copy of your catalog in iCloud is from \(dateText($0, now: now))." }
            ?? "No copy of your catalog has been uploaded to iCloud yet."
        return "\(age) \(iCloudProblem(status) ?? "Check in Finder whether iCloud Drive is up to date.")"
    }

    private static func iCloudFailureText(_ failure: ICloudCopyError) -> String {
        let advice = switch failure {
        case .unavailable:
            "iCloud Drive is off on this Mac. Turn it on in System Settings, or turn off the backup to iCloud Drive in chidori's Settings."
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

    // MARK: - Dates

    static func dateText(_ date: Date) -> String {
        date.formatted(date: .abbreviated, time: .shortened)
    }

    private static func dateText(_ date: Date, now: Date?) -> String {
        now.flatMap { relativeDate(date, now: $0) } ?? dateText(date)
    }

    /// The same as a text of its own, which begins with a capital letter.
    private static func rowText(_ date: Date, now: Date) -> String {
        let text = dateText(date, now: now)
        return text.prefix(1).uppercased() + text.dropFirst()
    }
}
