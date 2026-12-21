import ChidoriDomain

/// Presentation names for folder sort orders.
enum FolderSortText {
    static func name(for order: FolderSortOrder) -> String {
        order.rawValue
    }
}
