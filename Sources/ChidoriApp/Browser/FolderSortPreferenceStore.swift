import Foundation
import ChidoriDomain

/// Persists the chosen folder sort order in user defaults.
struct FolderSortPreferenceStore: @unchecked Sendable {
    static let defaultsKey = "folderSortOrder"
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func load() -> FolderSortOrder {
        guard let raw = defaults.string(forKey: Self.defaultsKey),
              let order = FolderSortOrder(rawValue: raw) else {
            return .filename
        }
        return order
    }

    func save(_ order: FolderSortOrder) {
        defaults.set(order.rawValue, forKey: Self.defaultsKey)
    }
}
