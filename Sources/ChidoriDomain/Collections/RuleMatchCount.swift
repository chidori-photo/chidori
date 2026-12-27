/// How many items the rules of a smart collection find.
public struct RuleMatchCount: Equatable, Sendable {
    /// As many as the smart collection has once it is open, so missing ones count too.
    public let total: Int
    /// How many of them are neither photos nor videos.
    public let unsupportedCount: Int

    public init(total: Int, unsupportedCount: Int) {
        self.total = total
        self.unsupportedCount = unsupportedCount
    }
}
