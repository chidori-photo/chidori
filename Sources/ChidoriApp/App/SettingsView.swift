import SwiftUI
import ChidoriServices

/// The Settings window.
public struct SettingsView: View {
    let model: AppModel

    public init(model: AppModel) {
        self.model = model
    }

    public var body: some View {
        Form {
            ThumbnailCacheSettingsView(model: model)
            if let problem = model.thumbnailCacheProblem {
                Section {
                    Text(problem)
                }
            }
            CatalogBackupSettingsView(model: model)
        }
        .formStyle(.grouped)
        .frame(width: 420)
    }
}

#if DEBUG
#Preview("Settings") {
    let model = PreviewFixtures.makeModel()
    model.catalogBackupStatus = CatalogBackupStatus(folder: PreviewFixtures.backupFolder, lastBackup: .now)
    return SettingsView(model: model)
}

#Preview("Settings: the backup failed") {
    let model = PreviewFixtures.makeModel()
    model.catalogBackupStatus = PreviewFixtures.overdueCatalogBackupStatus
    return SettingsView(model: model)
}

#Preview("Settings: no backup folder") {
    let model = PreviewFixtures.makeModel()
    model.catalogBackupStatus = CatalogBackupStatus(folder: nil)
    return SettingsView(model: model)
}

#Preview("Settings: thumbnails aren't kept") {
    SettingsView(model: PreviewFixtures.makeModelWithoutThumbnailCache())
}

#Preview("Settings: development build") {
    SettingsView(model: PreviewFixtures.makeModel())
}
#endif
