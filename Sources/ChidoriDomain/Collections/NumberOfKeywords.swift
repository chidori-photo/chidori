/// A number in a rule that asks how many keywords a photo has (decision 0023).
///
/// What counts is what the photo was given and stores (domain invariant D11). Keywords that are
/// only implied don't, so "Places > Rome" is one.
public struct NumberOfKeywords: Hashable, Comparable, Sendable {
    /// More than any photo has. Without a limit, a damaged catalog could hold any number.
    public static let largest = 9_999

    public let value: Int

    /// Nil below 0 and above `largest`, so that whoever has a `NumberOfKeywords` never has to check it.
    public init?(_ value: Int) {
        guard (0...Self.largest).contains(value) else { return nil }
        self.value = value
    }

    /// `Comparable` needs only this one, and makes `>`, `<=` and ranges of it.
    public static func < (one: NumberOfKeywords, other: NumberOfKeywords) -> Bool { one.value < other.value }

    /// How the number of a photo is compared. "Is not" is `CollectionRule.not` around `exactly`.
    ///
    /// Each comparison is a case of its own, although "less than 3" and "at most 2" find the same:
    /// the rule stays as the user put it.
    public enum Condition: Hashable, Sendable {
        case exactly(NumberOfKeywords)
        case lessThan(NumberOfKeywords)
        case atMost(NumberOfKeywords)
        case atLeast(NumberOfKeywords)
        case moreThan(NumberOfKeywords)
        /// Both ends count. A `ClosedRange` can't begin with the larger number.
        case between(ClosedRange<NumberOfKeywords>)

        /// Puts the two numbers in order.
        public static func between(_ one: NumberOfKeywords, and other: NumberOfKeywords) -> Condition {
            .between(min(one, other)...max(one, other))
        }
    }
}
