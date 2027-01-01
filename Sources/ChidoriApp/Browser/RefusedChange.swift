import Observation
import SwiftUI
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
        // Another item can stand for a chosen photo by now. Then the number would be wrong.
        guard chosen.count > 1, now == moment, !hasUnclear, selected.count < chosen.count,
              selected.isSubset(of: chosen) else {
            return nil
        }
        count = chosen.count
        goneCount = chosen.count - selected.count
        unreadCount = unread.intersection(chosen).subtracting(selected).count
        others = selected
        self.moment = moment
    }

    /// Whether these are still what the user has in front of him. Once he has gone on, they never are again,
    /// even if he selects the same ones.
    func areStillThere(among selected: Set<Int64>, at now: SeenPhotos.Moment) -> Bool {
        !others.isEmpty && now == moment && others == selected
    }

    var text: String {
        let photos = if goneCount < count {
            "\(goneCount.formatted()) of \(count.formatted()) photos"
        } else {
            count == 2 ? "Both photos" : "All \(count.formatted()) photos"
        }
        let are = goneCount == 1 ? "is" : "are"
        return switch unreadCount {
        case 0: "\(photos) changed on the NAS and \(are) no longer selected."
        case goneCount: "\(photos) couldn't be read and \(are) no longer selected."
        default: "\(photos) changed on the NAS or couldn't be read, and \(are) no longer selected."
        }
    }
}

/// What the user asked for when keywords were refused. Without the photos, of which the button takes others: their
/// details would stay in memory as long as the message is there.
struct RefusedKeywords {
    let edit: KeywordEdit
    let names: [String]
    let text: KeywordEntry.Typed
    let questions: KeywordQuestions?
    let chosen: ChosenKeyword?
    let asked: KeywordsToRepeat?
    let repeated: [ChosenKeyword]
    let keepsNumbers: Bool

    init(_ change: KeywordsToConfirm) {
        edit = change.edit
        names = change.names
        text = change.text
        questions = change.questions?.about(nil)
        chosen = change.chosen
        asked = change.asked
        repeated = change.repeated
        keepsNumbers = change.keepsNumbers
    }
}

/// A change that was refused, and that the message about it offers for the other photos.
struct RefusedChange {
    enum Change {
        /// Nil takes the label away.
        case label(ChidoriDomain.Label?)
        case rating(Rating)
        case keywords(RefusedKeywords)
    }

    let change: Change
    let photos: RefusedPhotos
    /// Whether the message has the button. Not if it names other keywords too, because the button adds or
    /// removes only the last ones.
    var hasButton = true
    /// Each one has another number. So a press that began on the button of one never ends on that of the next.
    fileprivate(set) var number = 0

    var button: String {
        let others = photos.others.count == 1 ? "the Other One" : "the Other \(photos.others.count.formatted())"
        return switch change {
        case .label(nil): "Remove Label from \(others)"
        case .label: "Label \(others)"
        case .rating(.unrated): "Remove Rating from \(others)"
        case .rating(.rejected): "Reject \(others)"
        case .rating(.stars): "Rate \(others)"
        case .keywords(let change):
            switch change.edit {
            case .add: "Add to \(others)"
            case .remove: "Remove from \(others)"
            }
        }
    }

    /// What the message says. For keywords, it names those first (`KeywordActionError.message`).
    func text(_ labels: ColorLabelText) -> String {
        let result: String? = switch change {
        case .label(nil): "No color label was removed."
        case .label(let label?):
            labels.names[label] == nil
                ? "None got the \(labels.labelTextInSentence(for: label))."
                : "None got the label \(labels.quoted(label))."
        case .rating(.unrated): "No rating was removed."
        case .rating(.rejected): "None was rejected."
        case .rating(let rating): "None got \(RatingText.name(for: rating))."
        case .keywords: nil
        }
        return [photos.text, result].compactMap(\.self).joined(separator: " ")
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
    @ObservationIgnored private var lastNumber = 0

    /// Each message of this kind comes with it, also one that is about something else (nil).
    func set(_ refused: RefusedChange?, for kind: ReferenceWritableKeyPath<RefusedChanges, RefusedChange?>) {
        lastNumber += 1
        var refused = refused
        refused?.number = lastNumber
        self[keyPath: kind] = refused
    }
}

extension AppModel {
    /// Another one once the user has gone on.
    var moment: SeenPhotos.Moment { .init(goneOn: seenPhotos.goneOnCount, filters: filtering.choiceCount) }

    /// What the messages say, with the number of photos if it is known.
    var labelErrorText: String? { refusedChanges.label?.text(labelText) ?? labelError?.userMessage }
    var ratingErrorText: String? { refusedChanges.rating?.text(labelText) ?? ratingError?.userMessage }
    var keywordErrorText: String? { keywordError?.message(refusedChanges.keywords?.text(labelText)) }

    /// Reads the photos of a refused change again. Nil if the message can't have their number, also if
    /// chidori wants to quit and doesn't wait for this.
    func readAgain(
        _ refused: PhotosToChange, _ details: PhotosToChange.Details, using environment: AppEnvironment
    ) async -> RefusedPhotos? {
        @MainActor final class Answer { var photos: RefusedPhotos? }
        let answer = Answer()
        await unlessQuitting {
            answer.photos = await $0.readRefusedItems(
                refused, known: details.items, unread: details.unread, using: environment)
        }
        return answer.photos
    }

    func offers(_ refused: RefusedChange) -> Bool {
        // What is selected is asked first, because a view that shows the button notices only that.
        let selected = selection.itemIDs
        return refused.hasButton && refused.photos.areStillThere(among: selected, at: moment)
    }

    /// Does a refused change for the photos that stayed selected, in the same way as for all of them. So the
    /// questions, limits, messages and undo are the same, and so is the refusal if one more has changed.
    ///
    /// - Parameter photos: Those that were selected when the press began.
    func changeOthers(_ refused: RefusedChange, for photos: PhotosMeant) {
        var photos = photos
        if !offers(refused) {
            photos.lookedSelected = false
        }
        switch refused.change {
        case .label(let label):
            // Starts now, as for a key (`perform`).
            Task.immediate { await chooseLabel(label, for: photos) }
        case .rating(let rating): chooseRating(rating, for: photos)
        case .keywords(let change): changeKeywords(again: change, of: photos)
        }
    }
}

/// Does the refused change for the other photos. There only as long as these are what the user sees.
struct OtherPhotosButton: View {
    let model: AppModel
    let refused: RefusedChange?

    var body: some View {
        if let refused, model.offers(refused) {
            PhotoButton(model: model, refuse: {
                // Says so in the message of its kind, and changes nothing.
                var photos = $0
                photos.lookedSelected = false
                model.changeOthers(refused, for: photos)
            }) {
                model.changeOthers(refused, for: $0)
            } label: {
                Text(refused.button)
            }
            .disabled(!model.enablesPhotoChanges)
            .id(refused.number)
        }
    }
}

#if DEBUG
#Preview("Some photos have changed") {
    let model = PreviewFixtures.makeModel()
    let ids = Array((model.folderContents?.snapshot.itemIDs ?? []).prefix(4))
    model.selection = MediaSelection(Set(ids.dropFirst()), activeID: ids.last ?? 0)
    model.refusedChanges.set(
        RefusedPhotos(
            chosen: Set(ids), at: model.moment, unread: [], selected: model.selection.itemIDs, now: model.moment,
            hasUnclear: false
        ).map { RefusedChange(change: .label(.red), photos: $0) },
        for: \.label)
    model.labelError = .itemsMoved
    return LibraryMessages(model: model, snapshot: PreviewFixtures.snapshot())
        .frame(width: 720)
}
#endif
