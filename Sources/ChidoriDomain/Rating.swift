/// A user's star rating, constrained to the closed 0...5 scale.
///
/// 0 means unrated (decision 0004 / domain invariant D9). The public
/// initializer is failable, so any `Rating` value that exists is valid.
public struct Rating: Hashable, Sendable, Comparable {
    public static let minimumStars = 0
    public static let maximumStars = 5
    public static let unrated = Rating(uncheckedStars: 0)

    /// The star count, always between `minimumStars` and `maximumStars`.
    public let stars: Int

    /// Returns nil unless `stars` is between 0 and 5 inclusive.
    public init?(_ stars: Int) {
        guard stars >= Self.minimumStars, stars <= Self.maximumStars else {
            return nil
        }
        self.stars = stars
    }

    /// Used only for the known-valid `unrated` constant.
    private init(uncheckedStars stars: Int) {
        self.stars = stars
    }

    public var isUnrated: Bool {
        stars == 0
    }

    public static func < (lhs: Rating, rhs: Rating) -> Bool {
        lhs.stars < rhs.stars
    }
}
