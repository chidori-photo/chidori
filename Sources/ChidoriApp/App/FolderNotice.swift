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
    init?(_ folder: Folder, isToBeFound: Bool) { nil }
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
}

/// Whether the user can start an index job now, and what has to happen before.
enum IndexChance {
    case now, afterIndexing, afterUnfinishedJob, withoutVolume
}

extension AppModel {
    var openFolderNotice: FolderNotice? { nil }
    var shownFolderNotice: FolderNotice? { nil }
    var folderWithFilterWarning: Int64? { filterMayLackPhotos ? shownContents?.folder?.id : nil }
    func dismissFolderMessage() {}
}

/// The texts don't depend on it yet.
extension LibrarySummaryText {
    static func staleText(wasFinished: Bool, chance: IndexChance) -> String {
        staleText(wasFinished: wasFinished)
    }

    static func notIndexedText(isRoot: Bool, showsSubfolders: Bool = false, chance: IndexChance) -> String {
        notIndexedText(isRoot: isRoot, showsSubfolders: showsSubfolders)
    }

    static func failureNotice(_ failure: FolderFailure, showsItems: Bool, chance: IndexChance) -> String {
        failureNotice(failure, showsItems: showsItems)
    }
}
