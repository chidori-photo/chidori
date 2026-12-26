import AppKit
import SwiftUI
import ChidoriDomain

/// A key that rates photos, as in Lightroom Classic: 1 to 5 for stars, X rejects, and 0 takes
/// either away. With Shift, the next photo follows.
struct RatingKey: Equatable {
    let rating: Rating
    let goesOn: Bool

    /// Nil if the event is another key.
    @MainActor
    init?(_ event: NSEvent) {
        guard event.type == .keyDown, event.modifierFlags.isDisjoint(with: [.command, .option, .control]) else {
            return nil
        }
        // With Shift, the key for 1 types an exclamation mark, so the key itself counts too.
        let characters = [event.charactersIgnoringModifiers, event.characters(byApplyingModifiers: [])]
        let found = RatingText.choices.first { characters.contains(Self.character(for: $0)) }
            // Caps Lock types an X.
            ?? (characters.contains("X") ? .rejected : nil)
        guard let found else {
            return nil
        }
        rating = found
        goesOn = event.modifierFlags.contains(.shift)
    }

    static func character(for rating: Rating) -> String {
        switch rating {
        case .unrated: "0"
        case .rejected: "x"
        case .stars(let stars): "\(stars.rawValue)"
        }
    }
}

/// Rating for photos, in the context menu and in the menu bar. The only place that decides what
/// both offer.
struct PhotoRatingMenu: View {
    let model: AppModel
    /// How many of the files can get a rating, or nil if that isn't known.
    let count: Int?
    /// Nil in the menu bar while that is closed, as for color labels (`PhotoLabelMenu`).
    let photos: PhotosInMenu?
    /// Only the menu bar has the keys, and what they do with Shift.
    var isInMenuBar = false

    var body: some View {
        Menu(RatingText.menuTitle(for: count)) {
            // What is left of a file that chidori can't show is that its rating can be removed.
            ForEach(!isInMenuBar && count == 0 ? [.unrated] : RatingText.choices, id: \.self) { rating in
                Toggle(isOn: Binding(
                    get: { photos?.isChecked(rating) == true }, set: { _ in choose(rating, goesOn: false) }
                )) {
                    Text(RatingText.name(for: rating))
                }
                .ratingKey(isInMenuBar ? rating : nil)
            }
            if isInMenuBar {
                Divider()
                ForEach(RatingText.choices, id: \.self) { rating in
                    Button(RatingText.nameWithNextPhoto(rating)) { choose(rating, goesOn: true) }
                        .ratingKey(rating, .shift)
                }
            }
        }
    }

    private func choose(_ rating: Rating, goesOn: Bool) {
        guard let event = NSApp.currentEvent, let key = RatingKey(event) else {
            // Chosen in the open menu, whose title named the photos.
            model.chooseRating(rating, for: photos, goesOn: goesOn)
            return
        }
        // The key counts and not the item, because macOS can take 1 for the item with Shift. And
        // nobody has read a title, so it is about what is selected now.
        SelectionMenuItems.ifForPhotos(event: event) { model.rate(with: key) }
    }
}

private extension View {
    @ViewBuilder
    func ratingKey(_ rating: Rating?, _ modifiers: EventModifiers = []) -> some View {
        if let rating {
            keyboardShortcut(KeyEquivalent(Character(RatingKey.character(for: rating))), modifiers: modifiers)
        } else {
            self
        }
    }
}

extension View {
    /// Asks before many photos get a rating or lose theirs.
    func confirmsRatings(model: AppModel) -> some View {
        confirmationDialog(
            model.ratingToConfirm?.title ?? "",
            isPresented: Binding(
                get: { model.ratingToConfirm != nil },
                set: { if !$0 { model.ratingToConfirm = nil } }
            ),
            presenting: model.ratingToConfirm
        ) { rating in
            Button(rating.button) { model.confirmRating(rating) }
        } message: { rating in
            Text(rating.message)
        }
    }
}
