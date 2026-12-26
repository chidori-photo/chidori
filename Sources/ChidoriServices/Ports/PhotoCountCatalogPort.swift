import ChidoriDomain

/// Counts the photos and videos of all folders.
public protocol PhotoCountCatalog: Sendable {
    /// What is directly in each known folder, all as of one moment. Every folder comes after
    /// the one it is in.
    ///
    /// Canceling the task stops the read, which then throws any error.
    func photoCounts() async throws -> [PhotoCount]
}
