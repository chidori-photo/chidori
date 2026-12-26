import ChidoriDomain

/// Use case: how many photos and videos have each keyword or one inside it.
public struct CountPhotosOfKeywords: Sendable {
    private let catalog: any PhotoCountCatalog

    public init(catalog: any PhotoCountCatalog) {
        self.catalog = catalog
    }

    public func execute() async throws -> [Int64: Int] {
        try await catalog.photoCountsOfKeywords()
    }
}
