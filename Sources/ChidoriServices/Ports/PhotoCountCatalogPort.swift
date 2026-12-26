import ChidoriDomain

/// Counts the photos and videos of all folders, and of all keywords.
public protocol PhotoCountCatalog: Sendable {
    /// What is directly in each known folder, all as of one moment. Every folder comes after
    /// the one it is in.
    ///
    /// Canceling the task stops the read, which then throws any error.
    func photoCounts() async throws -> [PhotoCount]

    /// How many photos and videos have each keyword or one inside it, by the ID of the keyword,
    /// all as of one moment. Each counts once. Missing items and unsupported files don't count.
    ///
    /// Canceling the task stops the read, which then throws any error.
    func photoCountsOfKeywords() async throws -> [Int64: Int]
}
