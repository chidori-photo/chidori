import SwiftUI
import ChidoriDomain

/// What the filter can ask of a rating, in the bar and in the View menu. Only one at a time,
/// because each of them includes or excludes the others.
struct FilterRatingItems: View {
    let model: AppModel

    var body: some View {
        item(nil)
        Divider()
        ForEach(FilterText.ratings, id: \.self) { rating in
            item(rating)
            if rating == .atLeast(.five) {
                Divider()
            }
        }
    }

    private func item(_ rating: RatingFilter?) -> some View {
        Toggle(rating.map(FilterText.rating) ?? FilterText.anyRating, isOn: Binding(
            get: { model.filtering.chosen.rating == rating },
            set: { _ in model.chooseFilterRating(rating) }
        ))
    }
}

/// The same as a button in the filter bar, which shows what is chosen. It keeps its width, so
/// that what follows stays in place.
struct FilterRatingMenu: View {
    let model: AppModel
    /// Whether there is only room for a symbol.
    let isShort: Bool

    /// Enough for each choice, which `everyRatingFitsIntoTheBar` checks.
    var width: CGFloat { isShort ? 52 : 122 }

    var body: some View {
        let isChosen = model.filtering.chosen.rating != nil
        menu
            .frame(width: width, height: 22)
            .chosenFrame(isChosen)
    }

    /// As wide as what is chosen.
    var menu: some View {
        let rating = model.filtering.chosen.rating
        let name = rating.map(FilterText.rating) ?? FilterText.anyRating
        return Menu {
            FilterRatingItems(model: model)
        } label: {
            if isShort {
                switch rating {
                case .atLeast(.five): Text(RatingText.short(.five))
                case .atLeast(let stars): Text("\(RatingText.short(stars))+")
                case nil: Image(systemName: "star")
                case .unrated: Image(systemName: "star.slash")
                case .rejected: Image(systemName: RatingText.rejectedSymbol)
                // The outline: not on.
                case .notRejected: Image(systemName: "xmark.square")
                }
            } else {
                Text(name)
            }
        }
        .menuStyle(.button)
        .buttonStyle(.borderless)
        // Borderless titles are gray.
        .foregroundStyle(.primary)
        .padding(.horizontal, isShort ? 3 : 5)
        .help(rating == nil ? "Show photos by their rating" : name)
        .accessibilityLabel(FilterText.ratingName)
        .accessibilityValue(name)
    }
}

#if DEBUG
#Preview("Ratings in the filter") {
    VStack {
        ForEach([nil] + FilterText.ratings, id: \.self) { rating in
            let model = PreviewFixtures.makeModel()
            let _ = model.filtering.chosen.rating = rating
            HStack {
                FilterRatingMenu(model: model, isShort: false)
                FilterRatingMenu(model: model, isShort: true)
            }
        }
    }
    .controlSize(.small)
    .font(.role(.explanation))
    .padding(24)
}
#endif
