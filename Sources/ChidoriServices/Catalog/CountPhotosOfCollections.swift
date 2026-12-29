import ChidoriDomain

/// Use case: how many photos and videos a smart collection has.
public struct CountPhotosOfCollections: Sendable {
    private let catalog: any PhotoCountCatalog

    public init(catalog: any PhotoCountCatalog) {
        self.catalog = catalog
    }

    /// The number that its rules give now. Throws what `PhotoCountCatalog.photoCount(inSmartCollection:)`
    /// does.
    ///
    /// `@concurrent` runs it off the main thread, whoever calls it.
    @concurrent
    public func execute(_ id: Int64) async throws -> CollectionPhotoCount {
        try await catalog.photoCount(inSmartCollection: id)
    }

    /// How many of the photos that are shown of the open one count. They stay there when they no longer
    /// fit, so its rules don't matter.
    @concurrent
    public func execute(shown itemIDs: [Int64]) async throws -> Int {
        try await catalog.photoCount(ofItems: itemIDs)
    }
}
