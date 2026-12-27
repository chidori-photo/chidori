import SwiftUI
import ChidoriDomain
import ChidoriServices

/// What is wrong with the library as a whole, wherever the user is in it. The details list it, and
/// their button in the window's toolbar has the number.
struct LibraryProblems {
    let failedFolders: [Folder]
    let nameConflicts: [NameConflict]
    /// What the user should do about the backups, or nil if they are fine. A damaged catalog isn't
    /// here: the danger stays above the photos.
    let backups: String?

    init(coverage: IndexCoverage?, backups: String?) {
        failedFolders = coverage?.failedFolders ?? []
        nameConflicts = coverage?.nameConflicts ?? []
        self.backups = backups
    }

    var count: Int { failedFolders.count + nameConflicts.count + (backups == nil ? 0 : 1) }

    /// The number for the toolbar, or nil without problems. It has room for four characters.
    var badge: String? {
        switch count {
        case 0: nil
        case ...999: "\(count)"
        default: Self.widestBadge
        }
    }

    static let widestBadge = "999+"

    /// All of them in words, or nil if there are none.
    var summary: String? {
        let parts = [
            backups == nil ? nil : "Backups need attention",
            failedFolders.isEmpty ? nil : LibrarySummaryText.failedFoldersText(count: failedFolders.count),
            nameConflicts.isEmpty ? nil : LibrarySummaryText.nameConflictsText(count: nameConflicts.count),
        ].compactMap(\.self)
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

extension AppModel {
    func libraryProblems(in snapshot: LibrarySnapshot?) -> LibraryProblems {
        LibraryProblems(coverage: snapshot?.coverage, backups: isCatalogDamaged ? nil : catalogBackupNotice)
    }
}

/// The first part of the details: each problem, and what can be done about it. One that is solved
/// goes by itself.
struct LibraryProblemsView: View {
    let model: AppModel
    let problems: LibraryProblems
    let onShowFolder: (Int64) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Problems")
                .font(.role(.heading))
            if let backups = problems.backups {
                LibraryMessage(.problem, backups) { CatalogBackupNoticeButtons(model: model) }
                    // Wraps onto more lines instead of being cut off.
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !problems.failedFolders.isEmpty {
                FailedFoldersView(
                    folders: problems.failedFolders,
                    chance: model.libraryStatus?.indexChance ?? .now,
                    // The same goes for all folders.
                    canRetry: model.canPerform(.retryFailed),
                    onShow: onShowFolder,
                    onRetry: { id in Task { await model.retryFolder(id) } },
                    onRetryAll: { model.perform(.retryFailed) }
                )
            }
            if !problems.nameConflicts.isEmpty {
                NameConflictsView(conflicts: problems.nameConflicts)
            }
        }
        .accessibilityElement(children: .contain)
    }
}

#if DEBUG
#Preview("Problems") {
    let model = PreviewFixtures.makeFailedFoldersModel(nameConflicts: PreviewFixtures.nameConflicts())
    model.catalogBackupStatus = PreviewFixtures.overdueCatalogBackupStatus
    return LibraryProblemsView(model: model, problems: model.libraryProblems(in: model.currentSnapshot)) { _ in }
        .padding(16)
        .frame(width: 560)
}
#endif
