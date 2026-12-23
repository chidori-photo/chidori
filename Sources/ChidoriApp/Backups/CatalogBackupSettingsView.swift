import SwiftUI
import ChidoriServices

/// The part of the Settings window for catalog backups.
struct CatalogBackupSettingsView: View {
    let model: AppModel

    var body: some View {
        Section("Catalog Backup") {
            if let status = model.catalogBackupStatus {
                if let folder = status.folder {
                    let text = CatalogBackupText.folder(folder)
                    LabeledContent("Folder") {
                        Text(text)
                            .lineLimit(1)
                            // The end of the path says the most.
                            .truncationMode(.head)
                            .help(text)
                    }
                    LabeledContent("Last backup", value: CatalogBackupText.lastBackup(status))
                } else {
                    message(CatalogBackupText.noFolder)
                }
                HStack {
                    ChooseBackupFolderButton(model: model)
                    if status.folder != nil {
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
                if let failure = status.failure {
                    message(CatalogBackupText.failureText(failure, status))
                }
                if status.folder != nil {
                    Text("Your labels are backed up to this folder once a day. The five newest backups are kept. Other files in the folder stay as they are.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } else if let reason = model.catalogBackupUnavailableReason {
                message(reason)
                    .foregroundStyle(.secondary)
            }
        }
        // Runs whenever the section appears, and again once the catalog is open.
        .task(id: model.isCatalogOpen) { await model.refreshCatalogBackupStatus() }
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
        if needsFolder {
            ChooseBackupFolderButton(model: model)
        }
        if model.catalogBackupStatus?.folder != nil {
            CatalogBackupButton(model: model)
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
                    AccessibilityNotification.Announcement(result).post()
                }
            }
        }
        .disabled(model.isBackingUpCatalog || !model.hasLibrary)
        .accessibilityHint("Copies the catalog with your labels to the NAS.")
    }
}

#if DEBUG
#Preview("Catalog backup: running") {
    let model = PreviewFixtures.makeModel()
    model.catalogBackupStatus = CatalogBackupStatus(folder: PreviewFixtures.backupFolder)
    model.isBackingUpCatalog = true
    return Form { CatalogBackupSettingsView(model: model) }
        .formStyle(.grouped)
        .frame(width: 420)
}
#endif
