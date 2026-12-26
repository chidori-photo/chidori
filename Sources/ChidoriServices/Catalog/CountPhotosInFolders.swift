import ChidoriDomain

/// Use case: how many photos and videos each folder has, with all its subfolders.
public struct CountPhotosInFolders: Sendable {
    private let catalog: any PhotoCountCatalog

    public init(catalog: any PhotoCountCatalog) {
        self.catalog = catalog
    }

    /// The numbers by the ID of the folder, without those in which nothing is indexed.
    ///
    /// `@concurrent` runs it off the main thread, whoever calls it.
    @concurrent
    public func execute() async throws -> [Int64: Int] {
        PhotoCount.totals(parentFirst: try await catalog.photoCounts())
    }
}
