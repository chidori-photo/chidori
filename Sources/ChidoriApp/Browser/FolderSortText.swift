import ChidoriDomain

/// Presentation names for folder sort orders.
enum FolderSortText {
    static func name(for order: FolderSortOrder) -> String {
        switch order {
        case .filename:
            return "Filename"
        case .captureDate:
            return "Capture Date"
        case .dateAdded:
            return "Date Added"
        case .random:
            return "Random"
        }
    }

    static func value(
        for order: FolderSortOrder, presetName: String?, includesSubfolders: Bool
    ) -> String {
        name(for: order)
    }
}
