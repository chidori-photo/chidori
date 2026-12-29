import ChidoriDomain

/// Knows everything in the catalog that decides whether a folder can be moved outside chidori.
public protocol MoveReadinessCatalog: Sendable {
    /// Whether the folder can be moved, all as of one moment. A folder that the catalog doesn't have, or
    /// that is missing, has no photos.
    ///
    /// Canceling the task stops the read, which then throws any error.
    ///
    /// - Parameters:
    ///   - now: The time, in milliseconds since the Unix epoch.
    ///   - failures: What chidori knows about this that isn't in the catalog.
    func moveReadiness(
        ofFolder folderID: Int64, at now: Int64, failures: ReadFailures
    ) async throws -> MoveReadiness
}
