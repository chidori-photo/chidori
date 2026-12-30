import Foundation

/// The order of a folder's photos that the user can choose.
///
/// The raw values are kept in the settings, so they must not change.
public enum FolderSortOrder: String, CaseIterable, Codable, Hashable, Sendable {
    case filename
    case captureDate
    case dateModified
    case dateAdded
    case random

    /// The same order as one that the catalog can read, or nil for random order,
    /// which comes from an ordering session instead (decision 0019).
    public var stored: StoredSortOrder? {
        switch self {
        case .filename: .filename
        case .captureDate: .captureDate
        case .dateModified: .dateModified
        case .dateAdded: .dateAdded
        case .random: nil
        }
    }
}

/// An order that follows from what the catalog knows about each item.
///
/// Every order is total and deterministic: ties fall back to canonical
/// filename, then the folder's canonical path, then item ID.
public enum StoredSortOrder: CaseIterable, Hashable, Sendable {
    case filename
    case captureDate
    case dateModified
    case dateAdded
}

/// Pure ordering rules shared by adapters, services and tests.
public enum FolderSort {
    /// Returns items, of one folder or of several, in the requested deterministic
    /// order.
    ///
    /// Filename orders by canonical name, then the folder's canonical path, then
    /// ID. Capture date and date added are newest first, with items missing that
    /// date placed last. Date modified is newest file first for every item, with
    /// no fallback to a capture date and no missing dates: it sorts by the file's
    /// modification time, including for photos that have a capture date. So the
    /// photos of all folders are mixed, and those with the same name are next to
    /// each other.
    public static func sorted(
        _ items: [MediaItem],
        by order: StoredSortOrder
    ) -> [MediaItem] {
        // Taking a path apart makes new strings, so it is done once for each item
        // and not in every comparison.
        let keys = items.map { SortKey($0, order) }
        return items.indices.sorted { keys[$0] < keys[$1] }.map { items[$0] }
    }

    private struct SortKey: Comparable {
        /// Nil for every item if the order is by filename.
        let date: Int64?
        let name: String
        /// Compared on its own and not as part of the whole path. There, the `/`
        /// after "Trip" would count too, and put "Trip" after "Trip 2".
        let folder: String
        let id: Int64

        init(_ item: MediaItem, _ order: StoredSortOrder) {
            date = switch order {
            case .filename: nil
            case .captureDate: item.captureDate
            case .dateModified: item.modifiedAt
            case .dateAdded: item.dateAdded
            }
            name = item.path.canonicalName
            folder = item.path.canonicalFolder
            id = item.id
        }

        static func < (lhs: SortKey, rhs: SortKey) -> Bool {
            if lhs.date != rhs.date {
                guard let left = lhs.date else { return false }
                guard let right = rhs.date else { return true }
                return left > right
            }
            // Swift compares tuples from left to right.
            return (lhs.name, lhs.folder, lhs.id) < (rhs.name, rhs.folder, rhs.id)
        }
    }
}
