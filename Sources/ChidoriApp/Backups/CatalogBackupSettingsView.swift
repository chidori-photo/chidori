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
                } else if let failure = status.failure {
                    message(CatalogBackupText.failureText(failure, status))
                }
                if status.folder != nil {
                    Text("Your labels are backed up to this folder once a day. The five newest backups are kept. Other files in the folder stay as they are.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } else if !model.backsUpCatalog {
                Text("A development build doesn't back up its catalog.")
                    .foregroundStyle(.secondary)
            }
        }
        // Runs whenever the section appears, and again once the catalog is open.
        .task(id: model.backsUpCatalog) { await model.refreshCatalogBackupStatus() }
    }

    private func message(_ text: String) -> some View {
        Text(text)
            // Wraps onto more lines instead of being cut off.
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// What helps with the message about backups in the status bar.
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

    private var needsFolder: Bool {
        guard model.backupFolderError == nil, let status = model.catalogBackupStatus, status.folder != nil else {
            return true
        }
        return status.failure == .folderMissing || status.failure == .folderInsideLibrary
    }
}

struct ChooseBackupFolderButton: View {
    let model: AppModel

    var body: some View {
        Button("Choose Folder…") {
            Task { await model.chooseBackupFolder() }
        }
        .disabled(!model.hasLibrary)
        .accessibilityLabel("Choose Backup Folder")
        .accessibilityHint("Opens the folder picker to choose where on the NAS the catalog is backed up.")
    }
}

/// Starts a backup, in the Settings window and in the status bar.
struct CatalogBackupButton: View {
    let model: AppModel

    var body: some View {
        Button("Back Up Now") {
            Task {
                await model.backUpCatalog()
                // Without this, a VoiceOver user wouldn't notice that it worked.
                if let status = model.catalogBackupStatus {
                    let result = status.failure.map { CatalogBackupText.failureText($0, status) }
                        ?? "The catalog is backed up."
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
