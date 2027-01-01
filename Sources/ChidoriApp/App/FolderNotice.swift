import ChidoriDomain
import ChidoriServices

/// What a message about a folder can be about. `ProblemState` saves these names, so changing one
/// brings back what the user dismissed.
enum FolderMessage: String, Codable {
    case missing
    case permissionDenied
    case unreadable
    case timedOut
    case notIndexed
    case mayHaveChanged
    /// Being indexed, or waiting for it.
    case indexing

    /// Nil if there is nothing to say.
    /// - Parameter isToBeFound: Whether the running job indexes the folder without being asked.
    init?(_ folder: Folder, isToBeFound: Bool) {
        if folder.isMissing {
            self = .missing
        } else if let failure = folder.failure {
            self = switch failure {
            case .permissionDenied: .permissionDenied
            case .unreadable: .unreadable
            case .timedOut: .timedOut
            }
        } else {
            switch folder.indexState {
            case .notIndexed: self = isToBeFound ? .indexing : .notIndexed
            case .stale: self = .mayHaveChanged
            case .indexing: self = .indexing
            case .indexed: return nil
            }
        }
    }
}

/// The one line about the state of the open folder. It says what is wrong and what can be done
/// now, so no second one has to explain a gray button.
struct FolderNotice: Equatable {
    let message: FolderMessage
    let folderID: Int64
    let kind: MessageKind
    let text: String
    /// Whether Try Again is beside it.
    let offersRetry: Bool
    /// Whether Resume Indexing is beside it, because its text speaks of the paused job.
    let offersResume: Bool
}

extension AppModel {
    /// What there is to say about the open folder, whether or not the user dismissed it.
    var openFolderNotice: FolderNotice? {
        guard let contents = shownContents, let folder = contents.folder,
              let message = folderMessage(of: folder) else {
            return nil
        }
        let chance = libraryStatus?.indexChance ?? .now
        let text = switch message {
        case .missing:
            LibrarySummaryText.missingFolderText
        case .permissionDenied, .unreadable, .timedOut:
            LibrarySummaryText.failureNotice(
                folder.failure ?? .unreadable, showsItems: !contents.allItems.isEmpty, chance: chance)
        case .notIndexed:
            LibrarySummaryText.notIndexedText(
                isRoot: folder.isRoot,
                showsSubfolders: FolderContentsView.showsOnlySubfolders(contents),
                chance: chance)
        case .mayHaveChanged:
            LibrarySummaryText.staleText(wasFinished: folder.lastCheckedAt != nil, chance: chance)
        case .indexing:
            LibrarySummaryText.indexingText(isBeingRead: folder.indexState == .indexing && isReadingOpenFolder)
        }
        let kind: MessageKind = switch message {
        case .missing, .permissionDenied, .unreadable, .timedOut: .problem
        case .notIndexed, .mayHaveChanged: .note
        case .indexing: .waiting
        }
        // Only these texts say what to do about a paused job (`LibrarySummaryText.waitText`).
        let speaksOfTheJob = chance == .afterUnfinishedJob && message != .missing && message != .indexing
        return FolderNotice(
            message: message, folderID: folder.id, kind: kind, text: text,
            offersRetry: chance == .now && !folder.isMissing && folder.failure != nil,
            offersResume: speaksOfTheJob)
    }

    /// The same, unless the user dismissed it.
    var shownFolderNotice: FolderNotice? {
        openFolderNotice.flatMap { problems.isDismissed($0.message, of: $0.folderID) ? nil : $0 }
    }

    /// The open folder while a message says that the filter can't find everything in it yet.
    var folderWithFilterWarning: Int64? {
        guard filterMayLackPhotos, let folderID = shownContents?.folder?.id,
              !filtering.dismissedWarnings.contains(folderID) else {
            return nil
        }
        return folderID
    }

    /// Whether a message is about the open folder and not the result of what the user just did.
    var hasFolderMessage: Bool { shownFolderNotice != nil || folderWithFilterWarning != nil }

    /// What the Library menu does, one message at a time, from top to bottom.
    func dismissFolderMessage() {
        if let notice = shownFolderNotice {
            problems.dismiss(notice.message, of: notice.folderID)
        } else if let folderID = folderWithFilterWarning {
            filtering.dismissedWarnings.insert(folderID)
        }
    }

    private func folderMessage(of folder: Folder) -> FolderMessage? {
        FolderMessage(folder, isToBeFound: folderList.marks.isToBeFound(folder))
    }

    /// Tells `problems` what a library load found out.
    /// - Parameter isListCurrent: Whether `folderList` is as new as what the window shows. While
    ///   indexing runs, it can be older, and a message that is over there may have come just now.
    func updateProblems(failureTimes: [Int64: Int64], isListCurrent: Bool) {
        problems.update(failureTimes: failureTimes, message: isListCurrent ? { [self] id in
            folderList.known([id]).first.flatMap(folderMessage)
        } : nil)
    }
}
