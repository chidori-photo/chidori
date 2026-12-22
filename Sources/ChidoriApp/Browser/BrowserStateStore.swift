import Foundation

/// One grid or filmstrip scroll position anchored to a snapshot item.
struct BrowserScrollAnchor: Codable, Equatable, Sendable {
    let itemID: Int64
    let offsetX: Double
    let offsetY: Double

    var isValid: Bool {
        itemID > 0 && offsetX.isFinite && offsetY.isFinite
    }
}

/// Saved browser state keyed to one catalog volume and root.
struct PersistedBrowserState: Codable, Equatable, Sendable {
    let volumeIdentityKey: String
    let rootCanonicalKey: String
    let folderID: Int64
    let selectedItemID: Int64?
    let gridScroll: BrowserScrollAnchor?
    let filmstripScroll: BrowserScrollAnchor?

    var isValid: Bool {
        !volumeIdentityKey.isEmpty
            && !rootCanonicalKey.isEmpty
            && folderID > 0
            && (selectedItemID == nil || (selectedItemID ?? 0) > 0)
            && (gridScroll?.isValid ?? true)
            && (filmstripScroll?.isValid ?? true)
    }
}

/// A scroll anchor plus a token so a grid applies each restore once.
struct BrowserScrollRestore: Equatable, Sendable {
    let anchor: BrowserScrollAnchor
    let token: Int
}

/// Persists browser state in user defaults or an in-memory slot for previews
/// and tests.
struct BrowserStateStore: @unchecked Sendable {
    static let defaultsKey = "browserState"

    init(defaults: UserDefaults = .standard) {
    }

    init(
        load: @escaping @Sendable () -> PersistedBrowserState?,
        save: @escaping @Sendable (PersistedBrowserState) -> Void
    ) {
        _ = load
        _ = save
    }

    static func ephemeral(initial: PersistedBrowserState? = nil) -> Self {
        _ = initial
        return BrowserStateStore(load: { nil }, save: { _ in })
    }

    func load() -> PersistedBrowserState? {
        nil
    }

    func save(_ state: PersistedBrowserState) {
    }

    func clear() {
    }
}

/// Serializes debounced state saves off the main actor.
actor BrowserStateWriter {
    private let store: BrowserStateStore

    init(store: BrowserStateStore) {
        self.store = store
    }

    func save(_ state: PersistedBrowserState) {
    }

    func clear() {
    }
}
