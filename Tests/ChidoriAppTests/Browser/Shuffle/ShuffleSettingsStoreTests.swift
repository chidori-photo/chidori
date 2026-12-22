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
    let text = #"{"configuration":{"algorithmVersion":1,"grouping":"colorLabel","runLimit":3,"strategy":"weighted","strength":0.3},"includesSubfolders":true,"version":1}"#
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
    // From a newer version of the settings, and of the shuffle.
    #"{"configuration":{"algorithmVersion":1,"strategy":"hierarchical"},"includesSubfolders":true,"version":2}"#,
    #"{"configuration":{"algorithmVersion":2,"strategy":"hierarchical"},"includesSubfolders":true,"version":1}"#,
    #"{"configuration":{"algorithmVersion":1,"strategy":"new"},"includesSubfolders":true,"version":1}"#,
    // Without one of the parts.
    #"{"configuration":{"algorithmVersion":1,"strategy":"hierarchical"},"version":1}"#,
    #"{"includesSubfolders":true,"version":1}"#,
    #"{"configuration":{"algorithmVersion":1,"strategy":"hierarchical"},"includesSubfolders":true}"#,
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

@Test func aPresetThatCannotBeReadLeavesTheOthersAndIsKept() throws {
    try withTemporaryDefaults { defaults in
        let store = ShuffleSettingsStore(defaults: defaults)
        var saved = ShufflePresets()
        try saved.save(.uniform, as: "First")
        try saved.save(try weightedSettings(), as: "Last")
        store.save(saved)
        let readable = try #require(defaults.array(forKey: presetsKey) as? [Data])
        try #require(readable.count == 2)
        let newer = Data(
            #"{"id":"6F1B7A3E-0000-4000-8000-000000000002","name":"New","settings":{"version":2}}"#
                .utf8)
        let nameless = Data(
            #"{"id":"6F1B7A3E-0000-4000-8000-000000000003","name":" ","settings":{"configuration":{"algorithmVersion":1,"strategy":"uniform"},"includesSubfolders":false,"version":1}}"#
                .utf8)
        let damaged = Data("{".utf8)
        defaults.set(
            [readable[0], newer, nameless, damaged, readable[1]], forKey: presetsKey)

        var presets = store.loadPresets()
        #expect(presets.named == saved.named)
        #expect(presets.unreadable.count == 3)

        // Changing another preset doesn't throw them away.
        try presets.rename(try #require(presets.named.first).id, to: "Renamed")
        store.save(presets)
        #expect(store.loadPresets() == presets)
        let after = Set(try #require(defaults.array(forKey: presetsKey) as? [Data]))
        #expect(after.isSuperset(of: [newer, nameless, damaged]))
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
