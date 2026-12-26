import SwiftUI
import ChidoriDomain
import ChidoriServices

/// The part of the Settings window for catalog backups: whether the catalog is backed up, the
/// folder on the volume, and iCloud Drive. Each is a section of its own, with what explains it
/// below.
struct CatalogBackupSettingsView: View {
    let model: AppModel
    /// Tests set the time.
    var now: () -> Date = { .now }
    /// SwiftUI draws a view again only if something changed that it reads, and the clock doesn't
    /// count. So this does, when "today" becomes "yesterday".
    @State private var dayChanges = 0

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
                        CatalogBackupButton(model: model)
                    }
                    RestoreBackupButtons(model: model)
                }
                // As in messages. All three have no room in one row otherwise.
                .controlSize(.small)
                if let reason = model.backupsNotShown {
                    LibraryMessage(.problem, reason)
                }
            }
        } header: {
            Text("Catalog Backup")
        } footer: {
            if let status, status.hasPlace, !status.isCatalogDamaged {
                explanation("chidori backs up your keywords, color labels and everything else in the catalog once a day.")
            }
        }
        // Only on this section, because each one would do it.
        .modifier(DamageAnnouncement(model: model))
        // Runs whenever the section appears, and again once the catalog is open.
        .task(id: model.isCatalogOpen) { await model.refreshCatalogBackupStatus() }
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
            if status.folder != nil {
                date("Last backup", CatalogBackupText.lastBackup(status, now: now), status.lastBackup)
            }
        } footer: {
            if status.folder != nil {
                explanation("The five newest backups and the one with the most labels, ratings and keywords are kept in this folder on the volume. Other files in it stay as they are.")
            }
        }
    }

    private func iCloudSection(_ status: ICloudCopyStatus, now: Date) -> some View {
        Section {
            Toggle("Also copy to iCloud Drive", isOn: Binding(
                get: { status.isOn },
                set: { isOn in
                    Task {
                        if let news = await model.setCopiesBackupsToICloud(isOn) {
                            // The library window can say the same at this moment.
                            Announcement.post(news, model.isCatalogDamaged ? .first : .middle)
                        }
                    }
                }
            ))
            .disabled(!model.hasLibrary)
            if status.isOn {
                date("Last copy", CatalogBackupText.lastICloudCopy(status, now: now), status.lastCopy)
            }
        } footer: {
            explanation("The five newest copies and the one with the most labels, ratings and keywords are kept in the folder “Chidori Backups”, in case the Mac and the volume are lost together. macOS uploads them. Turning this off keeps the existing copies.")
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
            .font(.caption)
            .foregroundStyle(Color.primary)
            // Wraps onto more lines instead of being cut off.
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// What helps with the message about backups above the photos.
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
            if let status = model.catalogBackupStatus, status.hasPlace {
                CatalogBackupButton(model: model)
            }
        }
    }

    /// Whether the message advises to choose a folder. After a refusal, the button
    /// is next to that one.
    private var needsFolder: Bool {
        guard model.backupFolderError == nil, let status = model.catalogBackupStatus else {
            return false
        }
        return status.folder == nil
            || [.notConnected, .folderMissing, .folderInsideLibrary].contains(status.failure)
    }
}

/// Says that the catalog is damaged, if it is, in the Settings window and where the library
/// would be.
struct DamagedCatalogMessage: View {
    let model: AppModel

    var body: some View {
        if let status = model.catalogBackupStatus, status.isCatalogDamaged {
            LibraryMessage(.danger, model.damageNotice(status)) { RestoreBackupButtons(model: model) }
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
    /// What VoiceOver calls the spinner.
    let progress: String
    let action: @MainActor () async -> Void

    var body: some View {
        Button {
            Task { await action() }
        } label: {
            // Keeps its place under the spinner, so that the button keeps its width.
            Text(title).opacity(isRunning ? 0 : 1)
        }
        .accessibilityLabel(title)
        .disabled(isRunning)
        .overlay {
            if isRunning {
                ProgressView()
                    .controlSize(.small)
                    .accessibilityLabel(progress)
            }
        }
    }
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

    var body: some View {
        SlowButton(title: "Back Up Now", isRunning: model.isBackingUpCatalog, progress: "Backing up the catalog") {
            if let result = await model.backUpCatalogNow() {
                // The library window can say the same at this moment.
                Announcement.post(result, model.isCatalogDamaged ? .first : .middle)
            }
        }
        .disabled(!model.hasLibrary)
        .accessibilityHint("Copies the catalog, with your keywords, color labels and everything else in it, to each place that is set up in Settings.")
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

#Preview("Catalog backup: running") {
    let model = PreviewFixtures.makeModel()
    model.catalogBackupStatus = CatalogBackupStatus(folder: PreviewFixtures.backupFolder)
    model.isBackingUpCatalog = true
    return Form { CatalogBackupSettingsView(model: model) }
        .formStyle(.grouped)
        .frame(width: SettingsView.width)
}
#endif
