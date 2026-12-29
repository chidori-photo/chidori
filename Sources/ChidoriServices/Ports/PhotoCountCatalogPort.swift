import ChidoriDomain

/// Counts the photos and videos of all folders, of all keywords, and of single smart collections.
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

    /// How many photos and videos the rules of a smart collection find, and what that follows from, all
    /// as of one moment. Missing items and unsupported files don't count.
    ///
    /// Canceling the task stops the read, which then throws any error.
    ///
    /// - Throws: What `SmartCollectionCatalog.itemIDs(inSmartCollection:)` does.
    func photoCount(inSmartCollection id: Int64) async throws -> CollectionPhotoCount

    /// How many of these items are neither missing nor unsupported files. Each has an ID only once.
    ///
    /// Canceling the task stops the read, which then throws any error.
    func photoCount(ofItems itemIDs: [Int64]) async throws -> Int
}
