import Foundation

/// Ordering applied to media items inside one folder (decision 0008 / M3).
///
/// Every order is total and deterministic: ties fall back to canonical
/// filename then item ID, except random order which uses random key then ID.
public enum FolderSortOrder: String, CaseIterable, Hashable, Sendable {
    case filename
    case captureDate
    case dateAdded
    case random
}

/// Pure ordering rules shared by adapters, services and tests.
public enum FolderSort {
    /// Returns items in the requested deterministic order.
    ///
    /// Filename orders by canonical key then ID. Capture date and date added
    /// are newest first, with items missing that date placed last. Random
    /// orders by persisted random key then ID so it stays stable across
    /// sessions until a folder is explicitly reshuffled.
    public static func sorted(
        _ items: [MediaItem],
        by order: FolderSortOrder
    ) -> [MediaItem] {
        switch order {
        case .filename:
            return items.sorted(by: filenameBefore)
        case .captureDate:
            return items.sorted { lhs, rhs in
                switch (lhs.captureDate, rhs.captureDate) {
                case let (left?, right?):
                    if left != right {
                        return left > right
                    }
                case (nil, _?):
                    return false
                case (_?, nil):
                    return true
                case (nil, nil):
                    break
                }
                return filenameBefore(lhs, rhs)
            }
        case .dateAdded:
            return items.sorted { lhs, rhs in
                if lhs.dateAdded != rhs.dateAdded {
                    return lhs.dateAdded > rhs.dateAdded
                }
                return filenameBefore(lhs, rhs)
            }
        case .random:
            return items.sorted { lhs, rhs in
                if lhs.randomKey != rhs.randomKey {
                    return lhs.randomKey < rhs.randomKey
                }
                return lhs.id < rhs.id
            }
        }
    }

    private static func filenameBefore(_ lhs: MediaItem, _ rhs: MediaItem) -> Bool {
        if lhs.path.canonicalKey != rhs.path.canonicalKey {
            return lhs.path.canonicalKey < rhs.path.canonicalKey
        }
        return lhs.id < rhs.id
    }
}
