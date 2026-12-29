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
        folderCanonicalKey: "library/photos",
        selectedItemID: 7,
        selectedItemCanonicalKey: "library/photos/b.jpg",
        gridScroll: BrowserScrollAnchor(
            itemID: 7,
            itemCanonicalKey: "library/photos/b.jpg",
            offsetX: 0,
            offsetY: 18
        ),
        filmstripScroll: BrowserScrollAnchor(
            itemID: 5,
            itemCanonicalKey: "library/photos/a.jpg",
            offsetX: 4,
            offsetY: 0
        ),
        sortOrder: .captureDate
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
    #expect(defaults.object(forKey: BrowserStateStore.defaultsKey) == nil)

    let invalid = PersistedBrowserState(
        volumeIdentityKey: "nas.local/photos",
        rootCanonicalKey: "",
        folderID: 0,
        folderCanonicalKey: "",
        selectedItemID: -1,
        selectedItemCanonicalKey: "",
        gridScroll: BrowserScrollAnchor(itemID: 0, offsetX: .nan, offsetY: 0),
        filmstripScroll: nil
    )
    #expect(!invalid.isValid)
    store.save(invalid)
    #expect(store.load() == nil)
}

/// chidori didn't save the sort order before #1064, nor several selected photos before that.
@Test func whatAnOlderVersionSavedCanStillBeRead() throws {
    let (defaults, suite) = try makeBrowserStateDefaults()
    defer { defaults.removePersistentDomain(forName: suite) }
    defaults.set(Data("""
        {"volumeIdentityKey": "nas.local/photos", "rootCanonicalKey": "library", "folderID": 2,
         "folderCanonicalKey": "library/photos", "selectedItemID": 7,
         "gridScroll": {"itemID": 7, "offsetX": 0, "offsetY": 18}}
        """.utf8), forKey: BrowserStateStore.defaultsKey)
    let state = try #require(BrowserStateStore(defaults: defaults).load())
    #expect(state.selectedItemID == 7)
    #expect(state.gridScroll == BrowserScrollAnchor(itemID: 7, offsetX: 0, offsetY: 18))
    #expect(state.sortOrder == nil)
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
