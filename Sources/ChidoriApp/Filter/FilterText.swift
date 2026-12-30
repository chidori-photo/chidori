import Foundation
import ChidoriDomain

/// What the window and VoiceOver say about the filter.
enum FilterText {
    static let clear = "Clear Filter"
    static let looking = "Looking for photos…"
    static let failed = "Couldn't filter the photos, so the view didn't change. Try again."
    static let notUpdated =
        "Couldn't filter the photos again after a change, so some may not fit the filter. Try again."
    static let mayLackPhotos =
        "Not everything here is completely indexed, so the filter may miss photos."
    /// The tooltip of the button for the bar while a smart collection is open.
    static let onlyFolders = "Only the photos of a folder can be filtered"
    static let nothingFound = "No photo here fits the filter."

    /// `formatted()` groups digits the way this Mac's region does.
    static func found(_ count: Int, of total: Int) -> String {
        "\(count.formatted()) of \(photos(total))"
    }

    static func photos(_ count: Int) -> String {
        count == 1 ? "1 photo" : "\(count.formatted()) photos"
    }

    /// What VoiceOver says once the photos of another filter are there.
    static func announcement(_ contents: OpenFolderContents) -> String {
        contents.filter.isEmpty
            ? "Filter cleared, \(photos(contents.allItems.count))"
            : "Filter shows \(found(contents.snapshot.count, of: contents.allItems.count))"
    }

    /// The keyword with those it is nested in, as in `Italy > Rome`.
    ///
    /// - Parameter keywords: Nil until they have been read.
    static func keyword(_ id: Int64, in keywords: KeywordTree?) -> String {
        guard let keywords else {
            return "Keyword"
        }
        let path = keywords.path(of: id).map(\.name.text)
        return path.isEmpty ? "Deleted keyword" : path.joined(separator: " > ")
    }

    /// The chosen keywords in the order that Finder would sort them.
    static func keywords(_ filter: MediaFilter, in keywords: KeywordTree?) -> [(id: Int64, name: String)] {
        filter.keywordIDs.map { (id: $0, name: keyword($0, in: keywords)) }.sorted {
            let order = $0.name.localizedStandardCompare($1.name)
            return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
        }
    }

    static let labelsName = "Color labels"
    static let anyLabel = "Any label"

    static let ratingName = "Rating"
    static let anyRating = "Any rating"

    /// What the filter can ask of a rating, in the order of the menus.
    static let ratings: [RatingFilter] =
        Rating.Stars.allCases.map(RatingFilter.atLeast) + [.unrated, .rejected, .notRejected]

    static func rating(_ rating: RatingFilter) -> String {
        switch rating {
        case .atLeast(.five): RatingText.name(for: .stars(.five))
        case .atLeast(let stars): "\(RatingText.name(for: .stars(stars))) or more"
        case .unrated: RatingText.name(for: .unrated)
        case .rejected: RatingText.name(for: .rejected)
        case .notRejected: "Not rejected"
        }
    }

    /// Everything that is chosen, in words. A photo needs all the keywords, but only one of
    /// the labels.
    static func summary(_ filter: MediaFilter, in keywords: KeywordTree?, labels text: ColorLabelText) -> String {
        let labels = ColorLabelText.choices.filter(filter.labels.contains).map(text.shortText)
        return (Self.keywords(filter, in: keywords).map(\.name) + [labels.joined(separator: " or "), filter.rating.map(rating) ?? ""])
            .filter { !$0.isEmpty }.joined(separator: ", ")
    }
}
