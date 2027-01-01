import Observation
import ChidoriDomain

/// What became of the photos of a change that reached none of them, because some are others by now. Made
/// once the window has read them again (`AppModel.readRefusedItems`).
struct RefusedPhotos: Equatable, Sendable {
    /// How many the change was for.
    let count: Int
    /// How many of them aren't selected anymore.
    let goneCount: Int
    /// How many of those the catalog couldn't read when they were selected. Nobody knows if they changed.
    let unreadCount: Int
    /// Those that stayed selected. They count as the window shows them now.
    let others: Set<Int64>
    let moment: SeenPhotos.Moment

    /// Nil if it can't be said how many aren't selected anymore: the user has gone on since, or only
    /// chidori's check of a folder can tell. A single photo needs no number.
    ///
    /// - Parameters:
    ///   - chosen: Those that the change was for, and all that were selected then.
    ///   - moment: When the user chose them.
    ///   - unread: Those that the catalog couldn't read then.
    ///   - selected: What is selected after they were read again.
    ///   - hasUnclear: Whether the picture of one of these showed another file (`SeenPhotos`).
    init?(
        chosen: Set<Int64>, at moment: SeenPhotos.Moment, unread: Set<Int64>, selected: Set<Int64>,
        now: SeenPhotos.Moment, hasUnclear: Bool
    ) {
        return nil
    }

    /// Whether these are still what the user has in front of him. Once he has gone on, they never are again,
    /// even if he selects the same ones.
    func areStillThere(among selected: Set<Int64>, at now: SeenPhotos.Moment) -> Bool {
        false
    }

    var text: String {
        ""
    }
}

/// A change that was refused, and that the message about it offers for the other photos.
struct RefusedChange {
    enum Change {
        /// Nil takes the label away.
        case label(ChidoriDomain.Label?)
        case rating(Rating)
        case keywords(KeywordsToConfirm)
    }

    let change: Change
    let photos: RefusedPhotos
    /// Whether the message has the button. Not if it names other keywords too, because the button adds or
    /// removes only the last ones.
    var hasButton = true
    /// Each one has another number. So a press that began on the button of one never ends on that of the next.
    fileprivate(set) var number = 0

    var button: String {
        ""
    }

    /// What the message says. For keywords, it names those first (`KeywordActionError.message`).
    func text(_ labels: ColorLabelText) -> String {
        ""
    }
}

/// The refused changes that the messages above the photos are about. Each belongs to the message of its kind,
/// and goes with it.
@MainActor
@Observable
final class RefusedChanges {
    /// For how many of them the window is reading the photos again (`AppModel.readRefusedItems`).
    var readCount = 0
    var label: RefusedChange?
    var rating: RefusedChange?
    var keywords: RefusedChange?

    /// Each message of this kind comes with it, also one that is about something else (nil).
    func set(_ refused: RefusedChange?, for kind: ReferenceWritableKeyPath<RefusedChanges, RefusedChange?>) {
        self[keyPath: kind] = refused
    }
}

extension AppModel {
    /// Another one once the user has gone on.
    var moment: SeenPhotos.Moment { .init(goneOn: 0, filters: 0) }

    /// What the messages say, with the number of photos if it is known.
    var labelErrorText: String? { refusedLabel?.text(labelText) ?? labelError?.userMessage }
    var ratingErrorText: String? { refusedRating?.text(labelText) ?? ratingError?.userMessage }
    var keywordErrorText: String? { keywordError?.userMessage }

    /// What the message about a label is about. Nil if it says something else.
    var refusedLabel: RefusedChange? { labelError == .itemsMoved ? refusedChanges.label : nil }
    var refusedRating: RefusedChange? { ratingError == .itemsMoved ? refusedChanges.rating : nil }

    func offers(_ refused: RefusedChange) -> Bool {
        false
    }

    /// Does a refused change for the photos that stayed selected, in the same way as for all of them. So the
    /// questions, limits, messages and undo are the same, and so is the refusal if one more has changed.
    ///
    /// - Parameter photos: Those that were selected when the press began.
    func changeOthers(_ refused: RefusedChange, for photos: PhotosMeant) {
    }
}
