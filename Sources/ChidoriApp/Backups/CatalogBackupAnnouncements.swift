import SwiftUI

extension View {
    /// Lets VoiceOver say what is new about backups in the messages above the photos.
    func announcesBackups(model: AppModel) -> some View {
        modifier(CatalogBackupAnnouncements(model: model))
    }
}

/// What the main window says about backups, by the names under which it notes them (`onNews`).
private enum BackupNews {
    static let refusedFolder = "refusedBackupFolder"
    static let damage = "catalogDamage"
    static let problems = "catalogBackupProblems"
}

extension AppModel {
    /// Lets VoiceOver say something about backups at once, with or without the main window. If
    /// that is closed, it doesn't say the same again when it is back.
    ///
    /// It compares with what it noted when it was closed, so what is said now goes into those
    /// notes. What else has happened meanwhile stays news.
    func sayAboutBackups(_ text: String, file: String = #fileID, line: Int = #line) {
        let damage = isCatalogDamaged ? catalogBackupStatus.map(CatalogBackupText.damaged) : nil
        let saysDamage = damage.map(text.contains) == true
        Announcement.post(text, saysDamage ? .first : .middle, file: file, line: line)
        guard isWindowClosed else {
            return
        }
        if saysDamage {
            valuesInClosedWindow[BackupNews.damage] = true
        }
        if let error = backupFolderError, text.contains(error.userMessage) {
            valuesInClosedWindow[BackupNews.refusedFolder] = error
        }
        if let status = catalogBackupStatus {
            let noted = valuesInClosedWindow[BackupNews.problems] as? [String] ?? []
            valuesInClosedWindow[BackupNews.problems] = noted + CatalogBackupText.problems(status, saidIn: text)
        }
    }
}

/// Lets VoiceOver say in the settings that the catalog is damaged or the backup folder can't
/// be used. The main window does so too, as either can be open alone. If both are, it is said
/// once (`Announcement.flush`).
struct DamageAnnouncement: ViewModifier {
    let model: AppModel

    func body(content: Content) -> some View {
        content
            .onChange(of: model.spokenBackupStatus?.isCatalogDamaged == true) { Self.announce(model) }
            .onChange(of: model.backupFolderError) { _, error in
                // Otherwise the main window says it.
                if model.isWindowClosed, let error {
                    model.sayAboutBackups(MessageKind.problem.spoken(error.userMessage))
                }
            }
    }

    /// Not whenever the text changes, because it also has the time of the newest backup and
    /// why Finder doesn't show it.
    static func announce(_ model: AppModel) {
        if model.isCatalogDamaged, let status = model.catalogBackupStatus {
            model.sayAboutBackups(MessageKind.danger.spoken(CatalogBackupText.damaged(status)))
        }
    }
}

private struct CatalogBackupAnnouncements: ViewModifier {
    let model: AppModel

    func body(content: Content) -> some View {
        content
            .onNews(of: model.backupFolderError, in: model, as: BackupNews.refusedFolder) { _, error in
                if let error {
                    Announcement.post(MessageKind.problem.spoken(error.userMessage))
                }
            }
            .onNews(of: model.spokenBackupStatus?.isCatalogDamaged == true, in: model, as: BackupNews.damage) { _, _ in
                DamageAnnouncement.announce(model)
            }
            .onNews(of: model.spokenBackupProblems, in: model, as: BackupNews.problems) { old, new in
                // One can be about the backup folder and one about iCloud Drive.
                let news = new.filter { !old.contains($0) }
                if !news.isEmpty {
                    Announcement.post(MessageKind.problem.spoken(news.joined(separator: " ")))
                }
            }
    }
}
