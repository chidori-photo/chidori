import ChidoriDomain

/// The photos of LightCraft that can't be compared. Not counted yet.
struct UncomparedPhotos {
    init(_ filters: [UInt64: AlbumFilter], labelNames: [Label: String], batchSize: Int = 50_000) {}

    mutating func add(_ photo: LightCraftPhoto, _ reason: PhotoResult) {}

    mutating func countAll() -> [UInt64: [PhotoResult: Int]] { [:] }
}
