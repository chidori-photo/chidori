import Foundation
import Testing
import ChidoriDomain
@testable import ChidoriApp

private func makeBrowserStateDefaults() throws -> (UserDefaults, String) {
    let suite = "chidori.browser-state.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defaults.removePersistentDomain(forName: suite)
    return (defaults, suite)
}

private func sampleBrowserState() -> PersistedBrowserState {
    PersistedBrowserState(
        volumeIdentityKey: "nas.local/photos",
        rootCanonicalKey: "library",
        folderID: 2,
        selectedItemID: 7,
        gridScroll: BrowserScrollAnchor(itemID: 7, offsetX: 0, offsetY: 18),
        filmstripScroll: BrowserScrollAnchor(itemID: 5, offsetX: 4, offsetY: 0)
    )
}

@Test func browserStateStoreRoundTripsAndRejectsCorruptOrInvalidData() throws {
    let (defaults, suite) = try makeBrowserStateDefaults()
    defer { defaults.removePersistentDomain(forName: suite) }
    let store = BrowserStateStore(defaults: defaults)
    #expect(store.load() == nil)

    let state = sampleBrowserState()
    store.save(state)
    #expect(store.load() == state)

    store.clear()
    #expect(store.load() == nil)

    defaults.set(Data("not json".utf8), forKey: BrowserStateStore.defaultsKey)
    #expect(store.load() == nil)

    let invalid = PersistedBrowserState(
        volumeIdentityKey: "nas.local/photos",
        rootCanonicalKey: "",
        folderID: 0,
        selectedItemID: -1,
        gridScroll: BrowserScrollAnchor(itemID: 0, offsetX: .nan, offsetY: 0),
        filmstripScroll: nil
    )
    #expect(!invalid.isValid)
    store.save(invalid)
    #expect(store.load() == nil)
}

@Test func ephemeralBrowserStateStoreNeverTouchesUserDefaults() {
    let state = sampleBrowserState()
    let store = BrowserStateStore.ephemeral()
    #expect(store.load() == nil)
    store.save(state)
    #expect(store.load() == state)
    store.clear()
    #expect(store.load() == nil)

    let seeded = BrowserStateStore.ephemeral(initial: state)
    #expect(seeded.load() == state)
    seeded.clear()
    #expect(seeded.load() == nil)
}
