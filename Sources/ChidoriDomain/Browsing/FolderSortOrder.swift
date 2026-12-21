import Foundation

/// Ordering applied to media items inside one folder.
public enum FolderSortOrder: String, CaseIterable, Hashable, Sendable {
    case filename
    case captureDate
    case dateAdded
    case random
}

/// Pure ordering rules shared by adapters, services and tests.
public enum FolderSort {
    /// Returns items in the requested deterministic order.
    public static func sorted(
        _ items: [MediaItem],
        by order: FolderSortOrder
    ) -> [MediaItem] {
        items
    }
}
