// Covers features/browsing/shuffle-settings.feature: what is remembered after a
// restart, and settings that can't be read.
import Foundation
import Testing
import ChidoriDomain
@testable import ChidoriApp

private let settingsKey = ShuffleSettingsStore.settingsKey
private let presetsKey = ShuffleSettingsStore.presetsKey

@Test func withoutSavedSettingsPhotosAreShuffledUniformly() throws {
    try withTemporaryDefaults { defaults in
        let store = ShuffleSettingsStore(defaults: defaults)
        #expect(store.loadSettings() == .uniform)
        #expect(store.loadPresets() == ShufflePresets())
        // Reading alone writes nothing.
        #expect(defaults.object(forKey: settingsKey) == nil)
        #expect(defaults.object(forKey: presetsKey) == nil)
    }
}

@Test func settingsAndPresetsAreThereAfterARestart() throws {
    try withTemporaryDefaults { defaults in
        var presets = ShufflePresets()
        try presets.save(try weightedSettings(), as: "Trips")
        try presets.save(.uniform, as: "Café")
        let store = ShuffleSettingsStore(defaults: defaults)
        store.save(try weightedSettings())
        store.save(presets)

        let restarted = ShuffleSettingsStore(defaults: defaults)
        #expect(restarted.loadSettings() == (try weightedSettings()))
        #expect(restarted.loadPresets() == presets)
    }
}

/// The saved form is a contract with settings already on disk.
@Test func settingsKeepTheirSavedForm() throws {
    let text = #"{"configuration":{"algorithmVersion":1,"grouping":"colorLabel","runLimit":3,"strategy":"weighted","strength":0.3},"includesSubfolders":true}"#
    try withTemporaryDefaults { defaults in
        let store = ShuffleSettingsStore(defaults: defaults)
        store.save(try weightedSettings())
        let saved = try #require(defaults.data(forKey: settingsKey))
        #expect(String(decoding: saved, as: UTF8.self) == text)

        let id = try #require(UUID(uuidString: "6F1B7A3E-0000-4000-8000-000000000001"))
        var presets = ShufflePresets()
        try presets.save(try weightedSettings(), as: "Trips", id: id)
        store.save(presets)
        let savedPresets = try #require(defaults.array(forKey: presetsKey) as? [Data])
        #expect(savedPresets.map { String(decoding: $0, as: UTF8.self) } == [
            #"{"id":"6F1B7A3E-0000-4000-8000-000000000001","name":"Trips","settings":\#(text)}"#
        ])
    }
}

private let unreadableSettings = [
    "not json",
    "{}",
    // From a newer version, or with a strategy that this one doesn't know.
    #"{"configuration":{"algorithmVersion":2,"strategy":"hierarchical"},"includesSubfolders":true}"#,
    #"{"configuration":{"algorithmVersion":1,"strategy":"new"},"includesSubfolders":true}"#,
    // Without one of the parts.
    #"{"configuration":{"algorithmVersion":1,"strategy":"hierarchical"}}"#,
    #"{"includesSubfolders":true}"#,
]

@Test(arguments: unreadableSettings)
func unreadableSettingsStayUntilOthersAreApplied(text: String) throws {
    try withTemporaryDefaults { defaults in
        defaults.set(Data(text.utf8), forKey: settingsKey)
        let store = ShuffleSettingsStore(defaults: defaults)

        #expect(store.loadSettings() == .uniform)
        // Presets are saved on their own, so changing them isn't applying settings.
        var presets = store.loadPresets()
        try presets.save(.uniform, as: "Trips")
        store.save(presets)
        #expect(defaults.data(forKey: settingsKey) == Data(text.utf8))

        store.save(try weightedSettings())
        #expect(store.loadSettings() == (try weightedSettings()))
        #expect(store.loadPresets() == presets)
    }
}

@Test func settingsOfAnotherTypeFallBackToUniform() throws {
    try withTemporaryDefaults { defaults in
        defaults.set("text", forKey: settingsKey)
        defaults.set(7, forKey: presetsKey)
        let store = ShuffleSettingsStore(defaults: defaults)
        #expect(store.loadSettings() == .uniform)
        #expect(store.loadPresets() == ShufflePresets())
        #expect(defaults.string(forKey: settingsKey) == "text")
        #expect(defaults.integer(forKey: presetsKey) == 7)
    }
}

@Test func aPresetThatCannotBeReadIsSkipped() throws {
    try withTemporaryDefaults { defaults in
        let store = ShuffleSettingsStore(defaults: defaults)
        var saved = ShufflePresets()
        try saved.save(.uniform, as: "First")
        try saved.save(try weightedSettings(), as: "Last")
        store.save(saved)
        let readable = try #require(defaults.array(forKey: presetsKey) as? [Data])
        try #require(readable.count == 2)
        let nameless = Data(
            #"{"id":"6F1B7A3E-0000-4000-8000-000000000003","name":" ","settings":{"configuration":{"algorithmVersion":1,"strategy":"uniform"},"includesSubfolders":false}}"#
                .utf8)
        let found = [readable[0], nameless, Data("{".utf8), readable[1]]
        defaults.set(found, forKey: presetsKey)

        #expect(store.loadPresets() == saved)
        // Reading alone writes nothing.
        #expect(defaults.array(forKey: presetsKey) as? [Data] == found)
    }
}

@Test func theStoreForPreviewsRemembersWithoutSettingsOnDisk() throws {
    var presets = ShufflePresets()
    try presets.save(.uniform, as: "Trips")
    let store = ShuffleSettingsStore.ephemeral(settings: try weightedSettings(), presets: presets)
    #expect(store.loadSettings() == (try weightedSettings()))
    #expect(store.loadPresets() == presets)
    store.save(ShuffleSettings.uniform)
    store.save(ShufflePresets())
    #expect(store.loadSettings() == .uniform)
    #expect(store.loadPresets() == ShufflePresets())
}
