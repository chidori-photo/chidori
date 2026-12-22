import Foundation

/// The order of a folder's photos that the user can choose.
///
/// The raw values are kept in the settings, so they must not change.
public enum FolderSortOrder: String, CaseIterable, Hashable, Sendable {
    case filename
    case captureDate
    case dateAdded
    case random

    /// The same order as one that the catalog can read, or nil for random order,
    /// which comes from an ordering session instead (decision 0019).
    public var stored: StoredSortOrder? {
        switch self {
        case .filename: .filename
        case .captureDate: .captureDate
        case .dateAdded: .dateAdded
        case .random: nil
        }
    }
}

/// An order that follows from what the catalog knows about each item.
///
/// Every order is total and deterministic: ties fall back to canonical
/// filename then item ID.
public enum StoredSortOrder: CaseIterable, Hashable, Sendable {
    case filename
    case captureDate
    case dateAdded
}

/// Pure ordering rules shared by adapters, services and tests.
public enum FolderSort {
    /// Returns items in the requested deterministic order.
    ///
    /// Filename orders by canonical key then ID. Capture date and date added
    /// are newest first, with items missing that date placed last.
    public static func sorted(
        _ items: [MediaItem],
        by order: StoredSortOrder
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
        }
    }

    private static func filenameBefore(_ lhs: MediaItem, _ rhs: MediaItem) -> Bool {
        if lhs.path.canonicalKey != rhs.path.canonicalKey {
            return lhs.path.canonicalKey < rhs.path.canonicalKey
        }
        return lhs.id < rhs.id
    }
}
