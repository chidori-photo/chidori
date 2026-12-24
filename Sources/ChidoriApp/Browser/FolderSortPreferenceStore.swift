import Foundation
import ChidoriDomain

/// Keeps how every folder is shown in the app's settings: the sort order, and whether the
/// photos of subfolders are there too. For previews and tests, it keeps that in memory.
struct FolderSortPreferenceStore: Sendable {
    static let defaultsKey = "folderSortOrder"
    static let showsSubfoldersKey = "showsPhotosInSubfolders"

    private let read: @Sendable (_ key: String) -> Any?
    private let write: @Sendable (_ key: String, _ value: Any) -> Void

    init(defaults: UserDefaults = .standard) {
        /// `UserDefaults` is safe to use from any thread, but Swift doesn't know
        /// that. `@unchecked` vouches for it.
        struct Box: @unchecked Sendable {
            let defaults: UserDefaults
        }
        let box = Box(defaults: defaults)
        read = { box.defaults.object(forKey: $0) }
        write = { box.defaults.set($1, forKey: $0) }
    }

    private init(
        read: @escaping @Sendable (String) -> Any?,
        write: @escaping @Sendable (String, Any) -> Void
    ) {
        self.read = read
        self.write = write
    }

    /// A volatile in-memory store that never reads or writes `UserDefaults`.
    static func ephemeral(initial: FolderSortOrder = .filename, showsSubfolders: Bool? = nil) -> Self {
        /// `@unchecked` because the compiler can't see that the lock protects `values`.
        final class Memory: @unchecked Sendable {
            private let lock = NSLock()
            private var values: [String: Any] = [:]

            func value(_ key: String) -> Any? {
                lock.withLock { values[key] }
            }

            func set(_ value: Any, for key: String) {
                lock.withLock { values[key] = value }
            }
        }
        let memory = Memory()
        let store = FolderSortPreferenceStore(
            read: { memory.value($0) }, write: { memory.set($1, for: $0) })
        store.save(initial)
        if let showsSubfolders { store.save(showsSubfolders: showsSubfolders) }
        return store
    }

    func load() -> FolderSortOrder {
        (read(Self.defaultsKey) as? String).flatMap(FolderSortOrder.init) ?? .filename
    }

    func save(_ order: FolderSortOrder) {
        write(Self.defaultsKey, order.rawValue)
    }

    /// Whether the photos of subfolders are shown. The first time, `initial` decides, and
    /// its answer is saved at once. Otherwise another sort order could change it later.
    func showsSubfolders(orSaving initial: () -> Bool) -> Bool {
        if let shows = read(Self.showsSubfoldersKey) as? Bool {
            return shows
        }
        let shows = initial()
        save(showsSubfolders: shows)
        return shows
    }

    func save(showsSubfolders: Bool) {
        write(Self.showsSubfoldersKey, showsSubfolders)
    }
}
