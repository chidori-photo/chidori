import ChidoriDomain

/// What the menus, the cells, the messages and VoiceOver say about ratings.
enum RatingText {
    /// The SF Symbol of a rejected photo. It has the letter of the key.
    static let rejectedSymbol = "xmark.square.fill"

    /// Everything a menu offers, in the order of the keys 0 to 5 and X.
    static let choices: [Rating] = [.unrated] + Rating.Stars.allCases.map(Rating.stars) + [.rejected]

    static func name(for rating: Rating) -> String {
        switch rating {
        case .unrated: "No rating"
        case .rejected: "Rejected"
        case .stars(.one): "1 star"
        case .stars(let stars): "\(stars.rawValue) stars"
        }
    }

    /// What VoiceOver says of a photo, or nil if it has no rating.
    static func spoken(_ rating: Rating) -> String? { rating == .unrated ? nil : name(for: rating) }

    static func stars(_ stars: Rating.Stars) -> String { String(repeating: "★", count: stars.rawValue) }

    /// Where five stars have no room.
    static func short(_ stars: Rating.Stars) -> String { "★\(stars.rawValue)" }

    /// The title of the menu that rates photos. A single one goes without saying.
    ///
    /// - Parameter photoCount: Nil if it isn't known how many of the files can get a rating.
    static func menuTitle(for photoCount: Int?) -> String {
        guard let photoCount, photoCount > 1 else {
            return "Rating"
        }
        return "Rating for \(photoCount.formatted()) Photos"
    }

    /// What was done, without the period at the end.
    ///
    /// - Parameters:
    ///   - change: What changed. Photos that had the rating already aren't in it.
    ///   - count: How many files were to get it.
    static func changed(_ rating: Rating, _ change: RatingChange, of count: Int) -> String {
        let reached = count - change.leftOutCount
        let photos = KeywordText.photos(reached)
        let done = if reached == 0 {
            "Nothing changed"
        } else if change.photos.isEmpty {
            UndoText.alreadyRated(rating, reached)
        } else {
            switch rating {
            case .unrated: "Rating removed from \(KeywordText.photos(change.photos.count, others: change.otherCount))"
            case .rejected: "Rejected \(photos)"
            case .stars: "\(name(for: rating)) given to \(photos)"
            }
        }
        return change.leftOutCount == 0 ? done : "\(done). \(KeywordText.leftOut(change.leftOutCount))"
    }
}
