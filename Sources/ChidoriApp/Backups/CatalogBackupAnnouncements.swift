import SwiftUI

extension View {
    /// Lets VoiceOver say what is new about backups in the messages above the photos.
    func announcesBackups(model: AppModel) -> some View {
        modifier(CatalogBackupAnnouncements(model: model))
    }
}

private struct CatalogBackupAnnouncements: ViewModifier {
    let model: AppModel

    func body(content: Content) -> some View {
        content
            .onChange(of: model.backupFolderError) { _, error in
                if let error {
                    Announcement.post(MessageKind.problem.spoken(error.userMessage))
                }
            }
            // Not whenever the text changes, because it also has the time of the newest backup
            // and why Finder doesn't show it.
            .onChange(of: model.isCatalogDamaged) { _, isDamaged in
                if isDamaged, let status = model.catalogBackupStatus {
                    Announcement.post(MessageKind.danger.spoken(CatalogBackupText.damaged(status)), .first)
                }
            }
            .onChange(of: model.catalogBackupProblems) { old, new in
                // One can be about the backup folder and one about iCloud Drive.
                let news = new.filter { !old.contains($0) }
                if !news.isEmpty {
                    Announcement.post(MessageKind.problem.spoken(news.joined(separator: " ")))
                }
            }
    }
}
