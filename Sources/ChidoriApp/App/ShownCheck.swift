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
    /// The folder that `AppModel.isRescanning` is about.
    var rescannedFolderID: Int64?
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

    /// What a message, the status and a title call these folders. Any thread may call it.
    nonisolated static func name(of folders: [Folder]) -> String {
        folders.count == 1 ? "“\(folders[0].displayName)”" : count(folders.count, "folder", "folders")
    }

    /// The number and what it counts. No line ends between them, because U+00A0 is a space that
    /// keeps the words beside it together. It needs nothing of the window, so any thread may call it.
    nonisolated static func count(_ count: Int, _ one: String, _ several: String) -> String {
        "\(count.formatted()) \(count == 1 ? one : several)".replacing(" ", with: "\u{A0}")
    }
}

/// What a check of chosen folders found, as the window says it.
struct FolderCheckResult: Equatable {
    let kind: MessageKind
    let text: String

    /// "Photos" are all items here, also videos and unsupported files, as for the button that says
    /// how many new ones are above.
    init(report: FolderCheckReport, folders: String, unreadable: String) {
        var parts: [String] = []
        /// Only the first number says that it counts photos.
        func addPhotos(_ count: Int, _ before: String = "", _ after: String = "") {
            guard count > 0 else { return }
            func words(_ noun: String) -> String {
                [before, parts.isEmpty ? noun : "", after].filter { !$0.isEmpty }.joined(separator: " ")
            }
            parts.append(ShownCheck.count(count, words("photo"), words("photos")))
        }
        func addFolders(_ count: Int, _ one: String, _ several: String) {
            guard count > 0 else { return }
            parts.append(ShownCheck.count(count, one, several))
        }
        addPhotos(report.newCount, "new")
        addPhotos(report.movedCount, "moved")
        addPhotos(report.changedCount, "changed")
        addPhotos(report.missingCount, "missing")
        addPhotos(report.returnedCount, "", "found again")
        addFolders(report.newFolderCount, "new folder", "new folders")
        addFolders(report.renamedFolderCount, "renamed folder", "renamed folders")
        addFolders(report.missingFolderCount, "missing folder", "missing folders")
        addFolders(report.returnedFolderCount, "folder found again", "folders found again")

        let unreadableCount = report.unreadableFolderIDs.count
        // Without any folder that it could look at, it knows nothing.
        let hasLooked = report.checkedFolderCount > 0 || !parts.isEmpty
        var sentences: [String] = []
        if hasLooked {
            sentences.append("Checked \(folders): \(parts.isEmpty ? "no changes" : parts.joined(separator: ", ")).")
        } else if report.missingFolders.isEmpty, report.waitingFolderCount == 0, unreadableCount == 0 {
            sentences.append("There was nothing to check in \(folders), because no folder there is completely indexed.")
        }
        if !report.missingFolders.isEmpty {
            let areSeveral = report.missingFolders.count > 1
            sentences.append("\(ShownCheck.name(of: report.missingFolders)) \(areSeveral ? "are" : "is") missing.")
        }
        if report.mayHaveMovedAway {
            // This check didn't look at the other folders. A copy that got a label in place of a moved
            // photo isn't mentioned, because checking that folder doesn't move the label back.
            sentences.append("If photos were moved to another folder, check that one too.")
        }
        if unreadableCount > 0 {
            // Without "itself", it would sound as if nothing was checked, although folders inside were.
            let itself = hasLooked && report.folderIDs == report.unreadableFolderIDs && unreadableCount == 1
            sentences.append("\(unreadable)\(itself ? " itself" : "") couldn't be read.")
        }
        if report.waitingFolderCount > 0 {
            let waiting = ShownCheck.count(report.waitingFolderCount, "folder", "folders")
            sentences.append(report.waitingFolderCount == 1
                ? "\(waiting) waits to be indexed and wasn't checked."
                : "\(waiting) wait to be indexed and weren't checked.")
        }
        text = sentences.joined(separator: " ")
        kind = unreadableCount > 0 ? .problem : parts.isEmpty ? .note : .done
    }
}
