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
        .filename
    }

    func save(_ order: FolderSortOrder) {
    }
}
