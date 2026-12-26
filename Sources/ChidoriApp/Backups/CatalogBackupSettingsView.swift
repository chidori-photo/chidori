import SwiftUI
import ChidoriServices

/// The part of the Settings window for catalog backups.
struct CatalogBackupSettingsView: View {
    let model: AppModel

    var body: some View {
        Section("Catalog Backup") {
            DamagedCatalogMessage(model: model)
            // It can also be there to find the backups of a catalog that couldn't be opened.
            if let status = model.catalogBackupStatus, !model.couldNotOpenCatalog {
                if let folder = status.folder {
                    let text = CatalogBackupText.folder(folder)
                    LabeledContent("Folder") {
                        value(text)
                            .lineLimit(1)
                            // The end of the path says the most.
                            .truncationMode(.head)
                            .help(text)
                    }
                    LabeledContent("Last backup") { value(CatalogBackupText.lastBackup(status)) }
                } else {
                    message(CatalogBackupText.noFolder)
                }
                HStack {
                    ChooseBackupFolderButton(model: model)
                    if !status.isCatalogDamaged, status.folder != nil || status.iCloud.isOn {
                        CatalogBackupButton(model: model)
                    }
                    if model.isBackingUpCatalog {
                        ProgressView()
                            .controlSize(.small)
                            .accessibilityLabel("Backing up the catalog")
                    }
                }
                if let error = model.backupFolderError {
                    message(error.userMessage)
                }
                if !status.isCatalogDamaged, let failure = status.failure {
                    message(CatalogBackupText.failureText(failure, status))
                }
                if status.folder != nil {
                    Text("Your labels are backed up to this folder once a day. The five newest backups are kept, the one with the most labels, ratings and keywords, and the last one from before chidori counted them. Other files in the folder stay as they are.")
                        .font(.caption)
                }
                iCloud(status.iCloud)
            } else if let reason = model.catalogBackupUnavailableReason {
                message(reason)
            }
        }
        .modifier(DamageAnnouncement(model: model))
        // Runs whenever the section appears, and again once the catalog is open.
        .task(id: model.isCatalogOpen) { await model.refreshCatalogBackupStatus() }
    }

    @ViewBuilder
    private func iCloud(_ status: ICloudCopyStatus) -> some View {
        Toggle("Also copy to iCloud Drive", isOn: Binding(
            get: { status.isOn },
            set: { isOn in
                Task {
                    if let failure = await model.setCopiesBackupsToICloud(isOn) {
                        // The library window can say the same at this moment.
                        Announcement.post(failure, model.isCatalogDamaged ? .first : .middle)
                    }
                }
            }
        ))
        .disabled(!model.hasLibrary)
        if status.isOn {
            LabeledContent("Last iCloud copy") { value(CatalogBackupText.lastICloudCopy(status)) }
            // A damaged catalog is reported above, for both places.
            if status.failure != .catalog(.catalogDamaged), let problem = CatalogBackupText.iCloudProblem(status) {
                message(problem)
            }
        }
        Text("Keeps the five newest copies, the one with the most labels, ratings and keywords, and the last one from before chidori counted them, in the folder “Chidori Backups”, in case the Mac and the NAS are lost together. macOS uploads them.")
            .font(.caption)
            .fixedSize(horizontal: false, vertical: true)
    }

    /// macOS shows values in a paler gray, which is hard to read.
    private func value(_ text: String) -> some View {
        Text(text).foregroundStyle(Color.primary)
    }

    private func message(_ text: String) -> some View {
        Text(text)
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
            if let status = model.catalogBackupStatus, status.folder != nil || status.iCloud.isOn {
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
        Button {
            Task {
                await model.showBackups()
                // The window doesn't announce it, because it would read the whole message again.
                if let reason = model.backupsNotShown {
                    Announcement.post(MessageKind.problem.spoken(reason))
                }
            }
        } label: {
            // Keeps its place under the spinner, so that the button keeps its width.
            Text("Show Backups in Finder").opacity(model.isLookingForBackups ? 0 : 1)
        }
        .accessibilityLabel("Show Backups in Finder")
        .disabled(model.isLookingForBackups)
        .accessibilityHint("Selects the newest backup.")
        // On a slow volume this takes a while.
        .overlay {
            if model.isLookingForBackups {
                ProgressView()
                    .controlSize(.small)
                    .accessibilityLabel("Looking for the backups")
            }
        }
    }
}

struct ChooseBackupFolderButton: View {
    let model: AppModel

    var body: some View {
        Button("Choose Backup Folder…") {
            Task { await model.chooseBackupFolder() }
        }
        .disabled(!model.hasLibrary)
        .accessibilityHint("Opens the folder picker to choose where on the NAS the catalog is backed up.")
    }
}

/// Starts a backup, in the Settings window and beside that message.
struct CatalogBackupButton: View {
    let model: AppModel

    var body: some View {
        Button("Back Up Now") {
            Task {
                if let result = await model.backUpCatalogNow() {
                    // The library window can say the same at this moment.
                    Announcement.post(result, model.isCatalogDamaged ? .first : .middle)
                }
            }
        }
        .disabled(model.isBackingUpCatalog || !model.hasLibrary)
        .accessibilityHint("Copies the catalog with your labels to each place that is set up in Settings.")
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
        .frame(width: 420)
}

#Preview("Catalog backup: running") {
    let model = PreviewFixtures.makeModel()
    model.catalogBackupStatus = CatalogBackupStatus(folder: PreviewFixtures.backupFolder)
    model.isBackingUpCatalog = true
    return Form { CatalogBackupSettingsView(model: model) }
        .formStyle(.grouped)
        .frame(width: 420)
}
#endif
