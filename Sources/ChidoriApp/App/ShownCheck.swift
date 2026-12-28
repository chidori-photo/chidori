import Foundation
import Observation
import ChidoriDomain
import ChidoriServices

/// What the window shows about checks for changes: which one goes on, and what the last one of
/// chosen folders found.
///
/// The rules about running checks are in `ChangeChecks`. This part only remembers what that said.
@MainActor
@Observable
final class ShownCheck {
    /// Whether the last check of all folders started by itself.
    var isAutomatic = false
    /// Whether it looks at folders, and doesn't only read photos without a fingerprint.
    var isLookingForChanges = true
    /// What the check that goes on calls the folders that the user chose, such as “Italy”. Nil if it
    /// is another check, also while that waits behind the one of chosen folders.
    var folders: String?
    /// The result of the last check of chosen folders, until the user dismisses it or
    /// starts another one.
    private(set) var result: FolderCheckResult?

    /// Which check goes on, if there is one.
    var kind: FolderCheck {
        if let folders {
            return .folders(folders)
        }
        guard isLookingForChanges else { return .onlyReadingPhotos }
        return isAutomatic ? .automatic : .user
    }

    /// `unreadable` is what to call the folders that couldn't be read.
    func show(_ report: FolderCheckReport, of folders: String, unreadable: String) {
        result = FolderCheckResult(report: report, folders: folders, unreadable: unreadable)
    }

    func dismissResult() {
        result = nil
    }

    /// What a message, the status and a title call these folders.
    static func name(of folders: [Folder]) -> String {
        folders.count == 1 ? "“\(folders[0].displayName)”" : LibrarySummaryText.foldersText(folders.count)
    }
}

/// What a check of chosen folders found, as the window says it.
struct FolderCheckResult: Equatable {
    let kind: MessageKind
    let text: String

    init(report: FolderCheckReport, folders: String, unreadable: String) {
        kind = .waiting
        text = ""
    }
}
