// Stub entry point for the rating value type; implementation follows the
// failing tests in Tests/ChidoriDomainTests.

public struct Rating: Hashable, Sendable, Comparable {
    public static let unrated = Rating(unchecked: 0)

    public let stars: Int

    /// Returns nil until the implementation lands.
    public init?(_ stars: Int) {
        return nil
    }

    private init(unchecked stars: Int) {
        self.stars = stars
    }

    public static func < (lhs: Rating, rhs: Rating) -> Bool {
        lhs.stars < rhs.stars
    }
}
