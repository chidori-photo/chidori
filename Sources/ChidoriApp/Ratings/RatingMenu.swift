import AppKit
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
            RatingMenuItems(
                choices: !isInMenuBar && count == 0 ? [.unrated] : RatingText.choices,
                isChecked: { photos?.isChecked($0) == true },
                key: { isInMenuBar ? key(for: $0) : nil },
                onSelect: { choose($0, goesOn: false) })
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

/// The choices of a rating menu, with a check mark at the current one.
struct RatingMenuItems: View {
    var choices = RatingText.choices
    let isChecked: (Rating) -> Bool
    /// Only the Photo menu shows keys (`PhotoRatingMenu`).
    var key: (Rating) -> KeyboardShortcut? = { _ in nil }
    let onSelect: (Rating) -> Void

    var body: some View {
        ForEach(choices, id: \.self) { rating in
            // In a menu, a `Toggle` is an item with a check mark.
            Toggle(isOn: Binding(get: { isChecked(rating) }, set: { _ in onSelect(rating) })) {
                Text(RatingText.name(for: rating))
            }
            .keyboardShortcut(key(rating))
        }
    }
}

/// The menu for the rating below the photos, beside the one for the color label (`PhotoLabelButton`)
/// and for the same photos. With several selected, it shows the rating of the active one.
struct PhotoRatingButton: View {
    let model: AppModel
    /// Whether there is only room for the number of stars.
    let isShort: Bool

    var body: some View {
        let rating = model.selectedItem?.rating ?? .unrated
        let target = model.nameOfPhotosToLabel
        let name = target.map { "Rating for \($0)" }
            ?? (model.selectedItemID == nil ? "Rating, nothing selected" : "Rating, photo still loading")
        Menu {
            RatingMenuItems(isChecked: { $0 == model.selectedItem?.rating }) { rating in
                model.chooseRating(rating, for: model.photosOfMenuItem)
                model.panels?.menuOfPhotosWasUsed()
            }
        } label: {
            title(rating, menuName: name)
        }
        .disabled(!model.canLabelSelectedItem)
        .help(target == nil ? "Select a photo or video to rate it" : "\(name): \(RatingText.name(for: rating))")
        .accessibilityLabel(name)
        .accessibilityValue(RatingText.name(for: rating))
    }

    /// As below the photos in the grid, or if it is short, in the filmstrip.
    ///
    /// AppKit takes the description of an image in a menu's title for the name of the whole menu.
    private func title(_ rating: Rating, menuName: String) -> some View {
        let (symbol, text): (String?, String?) = switch rating {
        case .stars(let stars): (nil, isShort ? RatingText.short(stars) : RatingText.stars(stars))
        case .rejected: (RatingText.rejectedSymbol, isShort ? nil : RatingText.name(for: rating))
        case .unrated: isShort ? ("star", nil) : (nil, RatingText.name(for: rating))
        }
        return HStack(spacing: 6) {
            if let symbol {
                Image(nsImage: NSImage(systemSymbolName: symbol, accessibilityDescription: menuName) ?? NSImage())
            }
            if let text {
                Text(text)
                    .monospacedDigit()
                    .lineLimit(1)
            }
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

#if DEBUG
#Preview("Rating of the active photo") {
    let model = PreviewFixtures.makeModel()
    return HStack(spacing: 24) {
        PhotoRatingButton(model: model, isShort: false)
        PhotoRatingButton(model: model, isShort: true)
    }
    .padding(24)
}
#endif
