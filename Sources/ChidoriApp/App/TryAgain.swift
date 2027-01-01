import ChidoriDomain
import ChidoriServices

/// What the buttons Try Again repeat, for messages about opening, sorting and showing something.
///
/// Each value belongs to one message of `AppModel` and is only used while that is there. None of them
/// is about a label, a rating or keywords: repeating such a change decides which photos it reaches (S9).
struct TryAgain {
    /// Photos in an order that couldn't be shown, with everything that the user chose for it.
    struct Order: Equatable {
        let source: PhotoSource
        let choice: OrderChoice
        let seed: SeedChoice
        /// See `PendingOrder`.
        let turnsOnSubfolders: Bool

        init(_ pending: PendingOrder) {
            source = pending.source
            choice = pending.choice
            seed = pending.seed
            turnsOnSubfolders = pending.turnsOnSubfolders
        }
    }

    /// Something that couldn't be shown in Finder or opened in another app.
    enum MediaAction: Equatable {
        /// The photo or video as the user saw it. If its item stands for another one by then, nothing opens.
        case item(MediaItem, MediaItemBrowserAction)
        case folder(Int64)
    }

    /// The folder that `browserError` is about when it is `.loadFailed`. Another one may be shown, or
    /// none. Nil if chidori didn't know yet which one to open.
    var folderID: Int64?
    /// For `sortError`.
    var order: Order?
    /// For `mediaActionError`. Gone as soon as the user goes on to another photo or folder, although the
    /// message stays.
    var mediaAction: MediaAction?
}

extension MediaItemActionError {
    /// Whether the same can work the next time, without a check for changes before.
    var canTryAgain: Bool {
        switch self {
        case .volumeUnavailable, .timedOut, .playerUnavailable, .actionFailed: true
        case .itemNotFound, .itemMoved, .itemMissing, .unsupportedAction, .fileNotFound, .folderNotFound: false
        }
    }
}
