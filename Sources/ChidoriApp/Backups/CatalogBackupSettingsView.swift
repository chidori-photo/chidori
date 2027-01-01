import SwiftUI
import ChidoriDomain
import ChidoriServices

/// The part of the Settings window for catalog backups: whether the catalog is backed up, the
/// folder on the volume, and iCloud Drive. Each is a section of its own, with what explains it
/// below. The two places begin with their switch.
struct CatalogBackupSettingsView: View {
    let model: AppModel
    /// Tests set the time.
    let now: () -> Date
    /// SwiftUI draws a view again only if something changed that it reads, and the clock doesn't
    /// count. So this does, when "today" becomes "yesterday".
    @State private var dayChanges = 0
    private let progress: CatalogBackupProgress?

    /// - Parameter progress: For previews, whose backups aren't real.
    init(model: AppModel, now: @escaping () -> Date = { .now }, progress: CatalogBackupProgress? = nil) {
        self.model = model
        self.now = now
        self.progress = progress
    }

    /// Nil also while the catalog isn't open. It can be there then to find the backups.
    private var status: CatalogBackupStatus? {
        model.couldNotOpenCatalog ? nil : model.catalogBackupStatus
    }

    var body: some View {
        let _ = dayChanges
        let now = now()
        Section {
            // The status comes first, so VoiceOver reads it before everything else.
            DamagedCatalogMessage(model: model)
            if let status {
                if !status.isCatalogDamaged {
                    statusMessage(status, now: now)
                }
            } else if let reason = unavailableReason {
                LibraryMessage(reason.kind, reason.text)
            }
            if !model.isCatalogDamaged, offersRestoring {
                HStack(spacing: 8) {
                    if status?.hasPlace == true {
                        CatalogBackupButton(model: model, hasProgressBar: true)
                    }
                    RestoreBackupButtons(model: model)
                }
                // As in messages. All three have no room in one row otherwise.
                .controlSize(.small)
                // Always there meanwhile, so that nothing below moves in the middle of a backup.
                if model.isBackingUpCatalog {
                    RunningCatalogBackup(model: model, progress: progress)
                }
                if let reason = model.backupsNotShown {
                    LibraryMessage(.problem, reason)
                }
            }
        } header: {
            Text("Catalog Backup")
        } footer: {
            if let status, status.hasPlace, !status.isCatalogDamaged {
                explanation("chidori backs up your keywords, color labels and everything else in the catalog once a day, and again after a lot of work.")
            }
        }
        // Only on this section, because each one would do it.
        .modifier(DamageAnnouncement(model: model))
        // Runs whenever the section appears, and again once the catalog is open.
        .task(id: model.isCatalogOpen) { await model.refreshCatalogBackupStatus() }
        // Ends with the window, and does nothing unless a copy is still to be uploaded.
        .task(id: status?.iCloud.isWaitingForUpload) { await model.followICloudUpload() }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged).receive(on: RunLoop.main)) { _ in
            dayChanges += 1
        }
        if let status {
            folderSection(status, now: now)
            iCloudSection(status.iCloud, now: now)
        }
    }

    private func statusMessage(_ status: CatalogBackupStatus, now: Date) -> some View {
        let (kind, text) = CatalogBackupText.settingsStatus(status, now: now)
        let full = CatalogBackupText.settingsStatus(status, now: nil).text
        // VoiceOver reads the tooltip too, so not the same text again.
        return LibraryMessage(kind, text, tooltip: full == text ? "" : full)
    }

    /// Why there is no status.
    private var unavailableReason: (kind: MessageKind, text: String)? {
        model.catalogBackupUnavailableReason.map { text in
            let kind: MessageKind = switch model.phase {
            case .opening: .waiting
            case .failed: .problem
            case .ready: .note
            }
            return (kind, text)
        }
    }

    /// Always, except in a development build, and if a backup can't help.
    private var offersRestoring: Bool {
        switch model.phase {
        case .opening: false
        case .failed(let error): error.offersRestoring
        case .ready: status != nil
        }
    }

    private func folderSection(_ status: CatalogBackupStatus, now: Date) -> some View {
        Section {
            placeSwitch("Back up to a folder on the volume", isOn: status.isFolderOn) {
                await model.setBacksUpToFolder($0)
            }
            // `LabeledContent` would put a long path below the label instead of shortening it.
            HStack(spacing: 8) {
                let text = status.folder.map(CatalogBackupText.folder) ?? "None chosen"
                Text("Folder")
                Spacer()
                Text(text)
                    .lineLimit(1)
                    // The end of the path says the most.
                    .truncationMode(.head)
                    .help(text)
                ChooseBackupFolderButton(model: model, title: "Choose…")
            }
            if let error = model.backupFolderError {
                LibraryMessage(.problem, error.userMessage)
            }
            // Also while it is off, because nothing of this is lost.
            if status.isFolderOn || status.lastBackup != nil {
                date("Last backup", CatalogBackupText.lastBackup(status, now: now), status.lastBackup)
            }
            if let duration = status.lastBackupDuration {
                timeTaken(CatalogBackupText.duration(duration))
            }
        } footer: {
            if status.folder != nil {
                explanation("All backups from today, the newest of each of the four days before and the one with the most labels, ratings, keywords and smart collections are kept in this folder. Other files in it stay as they are. Turning this off keeps the folder and its backups.")
            }
        }
    }

    private func iCloudSection(_ status: ICloudCopyStatus, now: Date) -> some View {
        Section {
            placeSwitch("Back up to iCloud Drive", isOn: status.isOn) {
                await model.setCopiesBackupsToICloud($0)
            }
            if status.isOn || status.lastCopy != nil {
                date("Last copy", CatalogBackupText.lastICloudCopy(status, now: now), status.lastCopy)
            }
            if let duration = status.lastCopyDuration {
                timeTaken(CatalogBackupText.iCloudDuration(duration))
            }
        } footer: {
            explanation("All copies from today, the newest of each of the four days before and the one with the most labels, ratings, keywords and smart collections are kept in the folder “Chidori Backups”, in case the Mac and the volume are lost together. macOS uploads them afterwards, which can take longer. Turning this off keeps the existing copies.")
        }
    }

    /// Switches a place for backups on or off. `change` returns what VoiceOver says then.
    private func placeSwitch(
        _ title: String, isOn: Bool, change: @escaping @MainActor (Bool) async -> String?
    ) -> some View {
        Toggle(title, isOn: Binding(
            get: { isOn },
            set: { isOn in
                Task {
                    if let news = await change(isOn) {
                        // The library window can say the same at this moment.
                        model.sayAboutBackups(news)
                    }
                }
            }
        ))
        .disabled(!model.hasLibrary)
    }

    private func timeTaken(_ text: String) -> some View {
        LabeledContent("Time taken") {
            value(text).monospacedDigit()
        }
    }

    private func date(_ title: String, _ text: String, _ date: Date?) -> some View {
        LabeledContent(title) {
            value(text)
                .monospacedDigit()
                .help(date.map(CatalogBackupText.dateText) ?? "")
        }
    }

    /// macOS shows values in a paler gray, which is hard to read.
    private func value(_ text: String) -> some View {
        Text(text).foregroundStyle(Color.primary)
    }

    /// The same goes for what stands below a section.
    private func explanation(_ text: String) -> some View {
        Text(text)
            .font(.role(.smallest))
            .foregroundStyle(Color.primary)
            // Wraps onto more lines instead of being cut off.
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// How far the backup is that is being made, in the settings and in the details. Put it there only
/// meanwhile. It asks about twice a second, for as long as it is there.
struct RunningCatalogBackup: View {
    let model: AppModel
    /// Nil if nobody can say. Here and not in the model, because nobody else needs it.
    @State private var progress: CatalogBackupProgress?

    /// - Parameter progress: For previews, whose backups aren't real.
    init(model: AppModel, progress: CatalogBackupProgress? = nil) {
        self.model = model
        _progress = State(initialValue: progress)
    }

    var body: some View {
        CatalogBackupProgressBar(progress: progress)
            .task { await model.followBackup { progress = $0 } }
    }
}

/// When the catalog was last backed up, for the details.
struct LastCatalogBackupLine: View {
    let model: AppModel
    /// The model learns it only a minute after the launch, so that no message about it comes
    /// while the first photos appear. But who opens the details wants to know it.
    @State private var early: CatalogBackupStatus?

    var body: some View {
        let status = model.catalogBackupStatus ?? early
        if let status {
            if let text = CatalogBackupText.lastBackupLine(status, now: .now) {
                Text(text)
                    .help(CatalogBackupText.lastBackupLine(status, now: nil) ?? "")
            }
        } else if let backups = model.environment?.catalogBackups {
            // Keeps the place.
            Text(" ")
                .task { early = await backups.status() }
        }
    }
}

/// How far the running backup is, and below it what chidori does and about how long that takes.
/// While nobody can say, the bar moves without a number, in the same place.
struct CatalogBackupProgressBar: View {
    let progress: CatalogBackupProgress?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            bar
                // AppKit lets its bar grow, also with Reduce Motion. A new bar for each percent
                // is there at once, as in the Dock.
                .id(progress?.percent)
            Text(progress.map(CatalogBackupText.progress) ?? CatalogBackupText.backingUp)
                .font(.role(.explanation))
                .monospacedDigit()
        }
        // One element that VoiceOver reads when its user goes there. It stays the same one while
        // the bars come and go. The trait says that it changes all the time, so VoiceOver doesn't
        // say every change.
        .accessibilityRepresentation {
            bar
                .accessibilityLabel("Backup")
                .accessibilityValue(progress.map(CatalogBackupText.spokenProgress) ?? CatalogBackupText.backingUp)
                .accessibilityAddTraits(.updatesFrequently)
        }
    }

    /// Without a value, macOS moves its bar all the time, and decides what that looks like with
    /// Reduce Motion.
    private var bar: some View { ProgressView(value: progress.map { Double($0.percent) }, total: 100) }
}

/// What helps with the message about backups, in the details or, about a damaged catalog, above the
/// photos.
struct CatalogBackupNoticeButtons: View {
    let model: AppModel

    var body: some View {
        if model.catalogBackupStatus?.isCatalogDamaged == true {
            // Another backup would fail, too.
            RestoreBackupButtons(model: model)
        } else {
            if needsFolder {
                ChooseBackupFolderButton(model: model)
            }
            if let status = model.catalogBackupStatus {
                if status.hasPlace {
                    CatalogBackupButton(model: model)
                } else if status.mayHaveBackups {
                    // The switches are there.
                    SettingsLink { Text("Open Settings…") }
                }
            }
        }
    }

    /// Whether the message advises to choose a folder.
    private var needsFolder: Bool {
        guard let status = model.catalogBackupStatus else {
            return false
        }
        return !status.mayHaveBackups
            || [.notConnected, .folderMissing, .folderInsideLibrary].contains(status.failure)
    }
}

/// Says that the catalog is damaged, if it is, in the Settings window and where the library
/// would be.
struct DamagedCatalogMessage: View {
    let model: AppModel
    var isInPlaceOfLibrary = false

    var body: some View {
        if let status = model.catalogBackupStatus, status.isCatalogDamaged {
            LibraryMessage(.danger, model.damageNotice(status, isInPlaceOfLibrary: isInPlaceOfLibrary)) {
                RestoreBackupButtons(model: model)
            }
        }
    }
}

/// What helps when the catalog is damaged or can't be used.
struct RestoreBackupButtons: View {
    let model: AppModel
    @Environment(\.openURL) private var openURL

    var body: some View {
        if model.offersBackupsInFinder {
            showBackups
        }
        Button("How to Restore") { openURL(CatalogBackupText.restoreSteps) }
            .accessibilityHint("Opens the steps in the browser.")
    }

    private var showBackups: some View {
        // On a slow volume this takes a while.
        SlowButton(
            title: "Show Backups in Finder", isRunning: model.isLookingForBackups, progress: "Looking for the backups"
        ) {
            await model.showBackups()
            // The window doesn't announce it, because it would read the whole message again.
            if let reason = model.backupsNotShown {
                Announcement.post(MessageKind.problem.spoken(reason))
            }
        }
        .accessibilityHint("Selects the newest backup.")
    }
}

/// A button that has a spinner in place of its title while it works.
private struct SlowButton: View {
    let title: String
    let isRunning: Bool
    /// Whether a bar beside the button shows that it works. Then it needs no spinner.
    var hasProgressBar = false
    /// What VoiceOver calls the spinner.
    let progress: String
    let action: @MainActor () async -> Void

    var body: some View {
        Button {
            Task { await action() }
        } label: {
            // Keeps its place under the spinner, so that the button keeps its width.
            Text(title).opacity(showsSpinner ? 0 : 1)
        }
        .accessibilityLabel(title)
        .disabled(isRunning)
        .overlay {
            if showsSpinner {
                ProgressView()
                    .controlSize(.small)
                    .accessibilityLabel(progress)
            }
        }
    }

    private var showsSpinner: Bool { isRunning && !hasProgressBar }
}

struct ChooseBackupFolderButton: View {
    let model: AppModel
    /// Shorter beside the folder. VoiceOver and Voice Control know the whole name too.
    var title = Self.name

    private static let name = "Choose Backup Folder…"

    var body: some View {
        Button(title) {
            Task { await model.chooseBackupFolder() }
        }
        .disabled(!model.hasLibrary)
        .accessibilityLabel(Self.name)
        .accessibilityInputLabels([title, Self.name])
        .accessibilityHint("Opens the folder picker to choose where on the volume the catalog is backed up.")
    }
}

/// Starts a backup, in the Settings window and beside that message.
struct CatalogBackupButton: View {
    let model: AppModel
    var hasProgressBar = false

    var body: some View {
        SlowButton(
            title: "Back Up Now", isRunning: model.isBackingUpCatalog, hasProgressBar: hasProgressBar,
            progress: CatalogBackupText.backingUp
        ) {
            if let result = await model.backUpCatalogNow() {
                // The library window can say the same at this moment.
                model.sayAboutBackups(result)
            }
        }
        .disabled(!model.hasLibrary)
        .accessibilityHint("Copies the catalog, with your keywords, color labels and everything else in it, to each place that is on in Settings.")
    }
}

#if DEBUG
#Preview("Catalog backup: iCloud is full") {
    let model = PreviewFixtures.makeModel()
    model.catalogBackupStatus = CatalogBackupStatus(
        folder: PreviewFixtures.backupFolder, lastBackup: .now,
        iCloud: ICloudCopyStatus(isOn: true, lastCopy: .now, upload: .iCloudFull)
    )
    return Form { CatalogBackupSettingsView(model: model) }
        .formStyle(.grouped)
        .frame(width: SettingsView.width)
}

#Preview("Catalog backup: only iCloud Drive") {
    let model = PreviewFixtures.makeModel()
    model.catalogBackupStatus = CatalogBackupStatus(
        folder: PreviewFixtures.backupFolder, isFolderOff: true, lastBackup: .now - 86_400, lastBackupDuration: 252,
        iCloud: ICloudCopyStatus(isOn: true, lastCopy: .now, lastCopyDuration: 2, upload: .waiting)
    )
    return Form { CatalogBackupSettingsView(model: model) }
        .formStyle(.grouped)
        .frame(width: SettingsView.width)
}

#Preview("Catalog backup: both off") {
    let model = PreviewFixtures.makeModel()
    model.catalogBackupStatus = CatalogBackupStatus(
        folder: PreviewFixtures.backupFolder, isFolderOff: true, lastBackup: .now, lastBackupDuration: 252)
    return Form { CatalogBackupSettingsView(model: model) }
        .formStyle(.grouped)
        .frame(width: SettingsView.width)
}

#Preview("Catalog backup: running") {
    let model = PreviewFixtures.makeModel()
    model.catalogBackupStatus = CatalogBackupStatus(folder: PreviewFixtures.backupFolder)
    model.isBackingUpCatalog = true
    return Form {
        CatalogBackupSettingsView(
            model: model, progress: CatalogBackupProgress(step: .sending, percent: 42, timeLeft: TimeLeft(seconds: 180)))
    }
        .formStyle(.grouped)
        .frame(width: SettingsView.width)
}
#endif
