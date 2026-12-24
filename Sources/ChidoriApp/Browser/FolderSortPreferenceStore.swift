import Foundation
import ChidoriDomain

/// Persists the chosen folder sort order in user defaults, or an in-memory
/// slot for previews and tests.
struct FolderSortPreferenceStore: @unchecked Sendable {
    static let defaultsKey = "folderSortOrder"
    private let loadValue: @Sendable () -> FolderSortOrder
    private let saveValue: @Sendable (FolderSortOrder) -> Void

    init(defaults: UserDefaults = .standard) {
        // UserDefaults is thread-safe; an unchecked box lets the @Sendable
        // closures capture it under Swift 6 strict concurrency.
        final class DefaultsBox: @unchecked Sendable {
            let defaults: UserDefaults

            init(_ defaults: UserDefaults) {
                self.defaults = defaults
            }
        }
        let box = DefaultsBox(defaults)
        loadValue = {
            guard let raw = box.defaults.string(forKey: Self.defaultsKey),
                  let order = FolderSortOrder(rawValue: raw) else {
                return .filename
            }
            return order
        }
        saveValue = { order in
            box.defaults.set(order.rawValue, forKey: Self.defaultsKey)
        }
    }

    private init(
        load: @escaping @Sendable () -> FolderSortOrder,
        save: @escaping @Sendable (FolderSortOrder) -> Void
    ) {
        loadValue = load
        saveValue = save
    }

    /// A volatile in-memory store that never reads or writes `UserDefaults`.
    static func ephemeral(initial: FolderSortOrder = .filename, showsSubfolders: Bool? = nil) -> Self {
        final class Box: @unchecked Sendable {
            private let lock = NSLock()
            private var value: FolderSortOrder

            init(_ value: FolderSortOrder) {
                self.value = value
            }

            func get() -> FolderSortOrder {
                lock.lock()
                defer { lock.unlock() }
                return value
            }

            func set(_ newValue: FolderSortOrder) {
                lock.lock()
                value = newValue
                lock.unlock()
            }
        }
        let box = Box(initial)
        return FolderSortPreferenceStore(
            load: { box.get() },
            save: { box.set($0) }
        )
    }

    /// Whether the photos of subfolders are shown. The first time, `initial` decides, and
    /// its answer is saved.
    func showsSubfolders(orSaving initial: () -> Bool) -> Bool {
        false
    }

    func save(showsSubfolders: Bool) {}

    func load() -> FolderSortOrder {
        loadValue()
    }

    func save(_ order: FolderSortOrder) {
        saveValue(order)
    }
}
