import ChidoriDomain
import ChidoriServices

/// Photos that the user asked for and that didn't come, because he canceled or something failed.
/// This decides what the window says about that. `AppModel.goBack` says it, and shows what was there
/// before.
struct FailedRequest {
    /// What to say, by the place where the window says it.
    enum Message: Equatable {
        case folder(AppModel.BrowserError)
        case order(AppModel.SortActionError)
        /// Without a problem, trying again may help.
        case collection(Int64, CollectionProblem?)
    }

    let source: PhotoSource
    let choice: OrderChoice
    let error: any Error
    /// The folder or smart collection in the window, or nil if there is nothing to go back to.
    let shown: PhotoSource?
    let shownChoice: OrderChoice
    /// Whether an order that the user chose before this one is complete and appears now.
    let showsEarlierChoice: Bool

    /// Whether another folder or smart collection was about to open.
    var isOpening: Bool { shown != source }

    /// Whether to say only after the next library load that the folder couldn't be read. That load
    /// reads the folder from before. If that fails too, one message is enough.
    var isSaidAfterLoad: Bool { isOpening && isOnlyAboutFolder && !isCanceled && !isFolderGone }

    /// The order in which the first folder is tried again if nothing is shown.
    var fallback: OrderChoice { shownChoice.withoutSession }

    /// What to say at once, or nil for nothing.
    var message: Message? {
        if isCanceled {
            return nil
        }
        if let id = source.collectionID {
            let problem = CollectionProblem(error, of: id)
            if isOpening || problem != nil {
                return .collection(id, problem)
            }
        }
        if isFolderGone {
            return isOpening || isOnlyAboutFolder ? .folder(.folderNotFound) : .order(.folderNotFound)
        }
        if isOnlyAboutFolder {
            // See `isSaidAfterLoad`.
            return isOpening ? nil : .folder(.loadFailed)
        }
        // What is left is about the order.
        if !isOpening {
            return .order(showsEarlierChoice ? .earlierChoiceShown(choice.progress) : .notChanged(choice.progress))
        }
        if shown != nil {
            return .order(isPlain ? .plainFolderNotOpened : .notOpened(choice.progress))
        }
        if choice == fallback {
            // The user gets what he chose after all. If that fails again, the load says so.
            return nil
        }
        return .order(isPlain ? .plainFolderInAnotherOrder : .shownAlone(choice.progress))
    }

    private var isCanceled: Bool { error is CancellationError }

    private var isFolderGone: Bool {
        if case CatalogError.folderNotFound = error { true } else { false }
    }

    private var isPlain: Bool { choice.plainOrder(of: source) != nil }

    /// Then only the folder couldn't be read, and no message about its order is needed.
    private var isOnlyAboutFolder: Bool { isPlain && choice == shownChoice }
}
