import SwiftUI
import ChidoriServices

/// The part of the Settings window that shows the last catalog backup.
struct CatalogBackupSettingsView: View {
    let model: AppModel

    var body: some View {
        Section("Catalog Backup") {
            if let status = model.catalogBackupStatus {
                LabeledContent("Last backup", value: CatalogBackupText.lastBackup(status))
                HStack {
                    CatalogBackupButton(model: model)
                    if model.isBackingUpCatalog {
                        ProgressView()
                            .controlSize(.small)
                            .accessibilityLabel("Backing up the catalog")
                    }
                }
                if let failure = status.failure {
                    Text(CatalogBackupText.failureText(failure))
                        // Wraps onto more lines instead of being cut off.
                        .fixedSize(horizontal: false, vertical: true)
                }
                Text("Your labels are backed up to “\(backupFolderName)” on the NAS once a day. The five newest backups are kept.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else if !model.backsUpCatalog {
                Text("A development build doesn't back up its catalog.")
                    .foregroundStyle(.secondary)
            }
        }
        // Runs whenever the section appears, and again once the catalog is open.
        .task(id: model.backsUpCatalog) { await model.refreshCatalogBackupStatus() }
    }
}

/// Starts a backup, in the Settings window and in the status bar.
struct CatalogBackupButton: View {
    let model: AppModel

    var body: some View {
        Button("Back Up Now") {
            Task {
                await model.backUpCatalog()
                // A failure is announced or shown elsewhere; without this, a
                // VoiceOver user wouldn't notice that it worked.
                if let status = model.catalogBackupStatus {
                    let result = status.failure.map(CatalogBackupText.failureText)
                        ?? "The catalog is backed up."
                    AccessibilityNotification.Announcement(result).post()
                }
            }
        }
        .disabled(model.isBackingUpCatalog || !hasLibrary)
        .accessibilityHint("Copies the catalog with your labels to the NAS.")
    }

    /// Without a root folder there is nothing to back up, and no NAS to put it on.
    private var hasLibrary: Bool {
        if case .ready = model.libraryState { true } else { false }
    }
}

#if DEBUG
#Preview("Catalog backup: running") {
    let model = PreviewFixtures.makeModel()
    model.catalogBackupStatus = CatalogBackupStatus()
    model.isBackingUpCatalog = true
    return Form { CatalogBackupSettingsView(model: model) }
        .formStyle(.grouped)
        .frame(width: 420)
}
#endif
