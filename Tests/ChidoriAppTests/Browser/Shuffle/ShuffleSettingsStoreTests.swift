// Covers features/browsing/shuffle-settings.feature: what is remembered after a
// restart, and settings that can't be read.
import Foundation
import Testing
import ChidoriDomain
@testable import ChidoriApp

private let settingsKey = ShuffleSettingsStore.settingsKey
private let presetsKey = ShuffleSettingsStore.presetsKey
private let seedKey = ShuffleSettingsStore.seedKey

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
    let text = #"{"configuration":{"algorithmVersion":1,"grouping":"colorLabel","runLimit":3,"strategy":"weighted","strength":0.3}}"#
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
    // Without a configuration.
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

// MARK: - The seed

private let otherSeed = ShuffleSeed(rawValue: 7)

/// The highest number doesn't fit in a signed one, and JSON must not round it.
@Test(arguments: [0, 42, UInt64.max])
func aSeedIsMadeOnceAndIsThereAfterARestart(number: UInt64) throws {
    try withTemporaryDefaults { defaults in
        let seed = ShuffleSeed(rawValue: number)
        #expect(ShuffleSettingsStore(defaults: defaults).seed { seed } == seed)
        // The saved form is a contract, as for the settings.
        let saved = try #require(defaults.data(forKey: seedKey))
        #expect(String(decoding: saved, as: UTF8.self) == String(number))

        #expect(ShuffleSettingsStore(defaults: defaults).seed { otherSeed } == seed)
    }
}

@Test func aNewSeedReplacesTheSavedOne() throws {
    try withTemporaryDefaults { defaults in
        let store = ShuffleSettingsStore(defaults: defaults)
        store.save(ShuffleSeed(rawValue: 1))
        store.save(ShuffleSeed(rawValue: 2))
        #expect(ShuffleSettingsStore(defaults: defaults).seed { otherSeed }.rawValue == 2)
    }
}

@Test(arguments: ["not json", "", "{}", "-1", "1.5", "18446744073709551616", #""42""#, "null"])
func aSeedThatCannotBeReadIsReplacedForGood(text: String) throws {
    try withTemporaryDefaults { defaults in
        defaults.set(Data(text.utf8), forKey: seedKey)
        #expect(ShuffleSettingsStore(defaults: defaults).seed { otherSeed } == otherSeed)
        #expect(ShuffleSettingsStore(defaults: defaults).seed { ShuffleSeed(rawValue: 8) } == otherSeed)
    }
}

@Test func aSeedOfAnotherTypeIsReplacedForGood() throws {
    try withTemporaryDefaults { defaults in
        defaults.set("42", forKey: seedKey)
        #expect(ShuffleSettingsStore(defaults: defaults).seed { otherSeed } == otherSeed)
        #expect(ShuffleSettingsStore(defaults: defaults).seed { ShuffleSeed(rawValue: 8) } == otherSeed)
    }
}

/// Up to version 0.1.3, chidori kept the seeds in the catalog, and a choice of subfolders in the settings
/// and in each preset.
@Test func settingsAndPresetsUpToVersion013StayReadable() throws {
    let settings = #"{"configuration":{"algorithmVersion":1,"grouping":"colorLabel","runLimit":3,"strategy":"weighted","strength":0.3},"includesSubfolders":true}"#
    let preset = #"{"id":"6F1B7A3E-0000-4000-8000-000000000001","name":"Trips","settings":\#(settings)}"#
    let weighted = try weightedSettings()
    try withTemporaryDefaults { defaults in
        defaults.set(Data(settings.utf8), forKey: settingsKey)
        defaults.set([Data(preset.utf8)], forKey: presetsKey)
        let store = ShuffleSettingsStore(defaults: defaults)

        #expect(store.seed { otherSeed } == otherSeed)
        store.save(ShuffleSeed(rawValue: 8))

        #expect(store.loadSettings() == weighted)
        #expect(store.loadPresets().named.map(\.name.rawValue) == ["Trips"])
        #expect(store.loadPresets().named.map(\.settings) == [weighted])
        #expect(defaults.data(forKey: settingsKey) == Data(settings.utf8))
        #expect(defaults.array(forKey: presetsKey) as? [Data] == [Data(preset.utf8)])
        #expect(store.seed { otherSeed }.rawValue == 8)
    }
}

/// The name is refused only since the toolbar shows it.
@Test func aPresetThatIsAlreadyNamedCustomStays() throws {
    let weighted = try weightedSettings()
    let settings = String(decoding: try JSONEncoder().encode(weighted), as: UTF8.self)
    let preset = #"{"id":"6F1B7A3E-0000-4000-8000-000000000001","name":"Custom","settings":\#(settings)}"#
    try withTemporaryDefaults { defaults in
        defaults.set([Data(preset.utf8)], forKey: presetsKey)
        let store = ShuffleSettingsStore(defaults: defaults)
        var presets = store.loadPresets()
        try presets.save(.uniform, as: "Trips")
        store.save(presets)
        #expect(store.loadPresets().named.map(\.name.rawValue) == ["Custom", "Trips"])
        #expect(store.loadPresets().named.first?.settings == weighted)
    }
}

@Test func applyingSettingsAndSavingPresetsKeepTheSeed() throws {
    try withTemporaryDefaults { defaults in
        let store = ShuffleSettingsStore(defaults: defaults)
        store.save(ShuffleSeed(rawValue: 8))
        store.save(try weightedSettings())
        store.save(ShufflePresets())
        #expect(store.seed { otherSeed }.rawValue == 8)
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
