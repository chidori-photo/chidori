import ChidoriDomain
import ChidoriServices

/// For tests in which the window is up to date: labels items as the catalog has
/// them now.
extension CatalogWriter where Self: CatalogStore {
    func setMediaItemColorLabels(ids: [Int64], label: Label?) throws -> [MediaItem] {
        let items = try mediaItems(ids: ids)
        for id in ids where !items.contains(where: { $0.id == id }) {
            throw CatalogError.mediaItemNotFound(id)
        }
        return try setMediaItemColorLabels(items, label: label).items
    }

    func setMediaItemColorLabel(itemID: Int64, label: Label?) throws -> MediaItem {
        guard let item = try setMediaItemColorLabels(ids: [itemID], label: label).first else {
            throw CatalogError.mediaItemNotFound(itemID)
        }
        return item
    }
}
