import SwiftUI
import ChidoriDomain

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
                .keyboardShortcut(isInMenuBar ? key(for: rating) : nil)
            }
            if isInMenuBar {
                Divider()
                ForEach(RatingText.choices, id: \.self) { rating in
                    Button(AnnotationKey.nameWithNextPhoto(RatingText.name(for: rating))) { choose(rating, goesOn: true) }
                        .keyboardShortcut(key(for: rating, goesOn: true))
                }
            }
        }
    }

    private func key(for rating: Rating, goesOn: Bool = false) -> KeyboardShortcut? {
        AnnotationKey.shortcut(for: .rating(rating), goesOn: goesOn, in: model)
    }

    private func choose(_ rating: Rating, goesOn: Bool) {
        AnnotationKey.perform(in: model) {
            model.chooseRating(rating, for: photos?.meant ?? model.photosOfMenuItem, goesOn: goesOn)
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
