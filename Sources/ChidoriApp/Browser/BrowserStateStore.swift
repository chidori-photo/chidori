import Foundation
import ChidoriDomain

/// One grid or filmstrip scroll position anchored to a snapshot item.
struct BrowserScrollAnchor: Codable, Equatable, Sendable {
    let itemID: Int64
    let itemCanonicalKey: String?
    let offsetX: Double
    let offsetY: Double

    init(
        itemID: Int64,
        itemCanonicalKey: String? = nil,
        offsetX: Double,
        offsetY: Double
    ) {
        self.itemID = itemID
        self.itemCanonicalKey = itemCanonicalKey
        self.offsetX = offsetX
        self.offsetY = offsetY
    }

    /// The same photo, so much farther down.
    func moved(by distance: Double) -> BrowserScrollAnchor {
        BrowserScrollAnchor(
            itemID: itemID, itemCanonicalKey: itemCanonicalKey, offsetX: offsetX, offsetY: offsetY + distance)
    }

    var isValid: Bool {
        itemID > 0
            && offsetX.isFinite
            && offsetY.isFinite
            && (itemCanonicalKey == nil || !(itemCanonicalKey ?? "").isEmpty)
    }
}

/// A selected item. After the catalog was rebuilt, another item can have its ID, but
/// not its path.
struct SavedSelectedItem: Codable, Equatable, Sendable {
    let id: Int64
    let canonicalKey: String?
}

/// Saved browser state keyed to one catalog volume and root.
struct PersistedBrowserState: Codable, Equatable, Sendable {
    /// Of a larger selection, only the active item is saved. The path of every
    /// selected item is read to save it, and compared to restore it.
    static let selectionLimit = 1_000
    let volumeIdentityKey: String
    let rootCanonicalKey: String
    let folderID: Int64
    let folderCanonicalKey: String
    /// The active one of the selected items.
    let selectedItemID: Int64?
    let selectedItemCanonicalKey: String?
    /// The selected items besides the active one, by ID. Nil without any, and in what
    /// chidori saved before several could be selected.
    var otherSelectedItems: [SavedSelectedItem]?
    let gridScroll: BrowserScrollAnchor?
    let filmstripScroll: BrowserScrollAnchor?
    /// The order in which the photos were scrolled there. Nil in what chidori saved before it
    /// kept this.
    var sortOrder: FolderSortOrder?

    var isValid: Bool {
        !volumeIdentityKey.isEmpty
            && !rootCanonicalKey.isEmpty
            && folderID > 0
            && !folderCanonicalKey.isEmpty
            && (selectedItemID == nil || (selectedItemID ?? 0) > 0)
            && (selectedItemCanonicalKey == nil || !(selectedItemCanonicalKey ?? "").isEmpty)
            && (gridScroll?.isValid ?? true)
            && (filmstripScroll?.isValid ?? true)
    }
}

/// A scroll anchor plus a token so a grid applies each restore once.
struct BrowserScrollRestore: Equatable, Sendable {
    let anchor: BrowserScrollAnchor
    let token: Int
    /// Says whether the view goes on to the active photo from there.
    var cause = ReturnCause.newView
}

/// Persists browser state as small JSON data in user defaults, or an
/// in-memory slot for previews and tests.
struct BrowserStateStore: @unchecked Sendable {
    static let defaultsKey = "browserState"
    private let loadValue: @Sendable () -> PersistedBrowserState?
    private let saveValue: @Sendable (PersistedBrowserState) -> Void
    private let clearValue: @Sendable () -> Void

    init(defaults: UserDefaults = .standard) {
        // UserDefaults is thread-safe; an unchecked box lets @Sendable
        // closures capture it under Swift 6 strict concurrency.
        final class DefaultsBox: @unchecked Sendable {
            let defaults: UserDefaults

            init(_ defaults: UserDefaults) {
                self.defaults = defaults
            }
        }
        let box = DefaultsBox(defaults)
        loadValue = {
            guard let data = box.defaults.data(forKey: Self.defaultsKey) else {
                return nil
            }
            guard let state = try? JSONDecoder().decode(PersistedBrowserState.self, from: data),
                  state.isValid else {
                // Corrupt or invalid saved state is discarded so it cannot
                // mislead later launches.
                box.defaults.removeObject(forKey: Self.defaultsKey)
                return nil
            }
            return state
        }
        saveValue = { state in
            guard state.isValid,
                  let data = try? JSONEncoder().encode(state) else {
                return
            }
            box.defaults.set(data, forKey: Self.defaultsKey)
        }
        clearValue = {
            box.defaults.removeObject(forKey: Self.defaultsKey)
        }
    }

    init(
        load: @escaping @Sendable () -> PersistedBrowserState?,
        save: @escaping @Sendable (PersistedBrowserState) -> Void
    ) {
        self.init(load: load, save: save, clear: {})
    }

    private init(
        load: @escaping @Sendable () -> PersistedBrowserState?,
        save: @escaping @Sendable (PersistedBrowserState) -> Void,
        clear: @escaping @Sendable () -> Void
    ) {
        loadValue = load
        saveValue = save
        clearValue = clear
    }

    static func ephemeral(initial: PersistedBrowserState? = nil) -> Self {
        final class Box: @unchecked Sendable {
            private let lock = NSLock()
            private var value: PersistedBrowserState?

            init(_ value: PersistedBrowserState?) {
                self.value = value
            }

            func get() -> PersistedBrowserState? {
                lock.lock()
                defer { lock.unlock() }
                return value
            }

            func set(_ newValue: PersistedBrowserState?) {
                lock.lock()
                value = newValue
                lock.unlock()
            }
        }
        let box = Box(initial?.isValid == true ? initial : nil)
        return BrowserStateStore(
            load: {
                guard let state = box.get(), state.isValid else {
                    return nil
                }
                return state
            },
            save: { state in
                guard state.isValid else {
                    return
                }
                box.set(state)
            },
            clear: { box.set(nil) }
        )
    }

    func load() -> PersistedBrowserState? {
        loadValue()
    }

    func save(_ state: PersistedBrowserState) {
        saveValue(state)
    }

    func clear() {
        clearValue()
    }
}

/// Serializes debounced state saves off the main actor.
/// Serializes browser state writes so a debounced background save cannot
/// overwrite a later explicit flush. The lock also lets termination flush
/// synchronously without hopping back to the main actor.
actor BrowserStateWriter {
    private final class Ordering: @unchecked Sendable {
        let lock = NSLock()
        var latestGeneration = 0
    }

    private let store: BrowserStateStore
    private let ordering = Ordering()

    init(store: BrowserStateStore) {
        self.store = store
    }

    /// Background save performed on the actor's executor, off the main
    /// actor.
    func save(_ state: PersistedBrowserState, generation: Int) {
        write(state, generation: generation)
    }

    /// Synchronous save for termination or window close, where an async hop
    /// may not finish before the process exits. It shares the same generation
    /// ordering as background saves so an older debounced write cannot
    /// overwrite it.
    nonisolated func flush(_ state: PersistedBrowserState, generation: Int) {
        write(state, generation: generation)
    }

    /// Writes `state` unless a newer generation has already been written.
    /// `generation` is allocated on the main actor in call order, so a slower
    /// earlier debounced task cannot overwrite a later save or flush.
    private nonisolated func write(_ state: PersistedBrowserState, generation: Int) {
        ordering.lock.lock()
        defer { ordering.lock.unlock() }
        guard generation >= ordering.latestGeneration else {
            return
        }
        ordering.latestGeneration = generation
        store.save(state)
    }

    nonisolated func clear() {
        ordering.lock.lock()
        defer { ordering.lock.unlock() }
        ordering.latestGeneration += 1
        store.clear()
    }
}
