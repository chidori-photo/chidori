// Covers features/browsing/shuffle-settings.feature: what is remembered after a
// restart, and settings that can't be read.
import Foundation
import Testing
import ChidoriDomain
@testable import ChidoriApp

private let settingsKey = ShuffleSettingsStore.settingsKey
private let seedKey = ShuffleSettingsStore.seedKey

@Test func withoutSavedSettingsPhotosAreShuffledUniformly() throws {
    try withTemporaryDefaults { defaults in
        let store = ShuffleSettingsStore(defaults: defaults)
        #expect(store.loadSettings() == .uniform)
        // Reading alone writes nothing.
        #expect(defaults.object(forKey: settingsKey) == nil)
    }
}

@Test func settingsAreThereAfterARestart() throws {
    try withTemporaryDefaults { defaults in
        ShuffleSettingsStore(defaults: defaults).save(try weightedSettings())
        #expect(ShuffleSettingsStore(defaults: defaults).loadSettings() == (try weightedSettings()))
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
        #expect(defaults.data(forKey: settingsKey) == Data(text.utf8))

        store.save(try weightedSettings())
        #expect(store.loadSettings() == (try weightedSettings()))
    }
}

@Test func settingsOfAnotherTypeFallBackToUniform() throws {
    try withTemporaryDefaults { defaults in
        defaults.set("text", forKey: settingsKey)
        let store = ShuffleSettingsStore(defaults: defaults)
        #expect(store.loadSettings() == .uniform)
        #expect(defaults.string(forKey: settingsKey) == "text")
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

/// Up to version 0.1.3, chidori kept the seeds in the catalog, and a choice of subfolders in the settings.
@Test func settingsUpToVersion013StayReadable() throws {
    let settings = #"{"configuration":{"algorithmVersion":1,"grouping":"colorLabel","runLimit":3,"strategy":"weighted","strength":0.3},"includesSubfolders":true}"#
    let weighted = try weightedSettings()
    try withTemporaryDefaults { defaults in
        defaults.set(Data(settings.utf8), forKey: settingsKey)
        let store = ShuffleSettingsStore(defaults: defaults)

        #expect(store.seed { otherSeed } == otherSeed)
        store.save(ShuffleSeed(rawValue: 8))

        #expect(store.loadSettings() == weighted)
        #expect(defaults.data(forKey: settingsKey) == Data(settings.utf8))
        #expect(store.seed { otherSeed }.rawValue == 8)
    }
}

@Test func applyingSettingsKeepsTheSeed() throws {
    try withTemporaryDefaults { defaults in
        let store = ShuffleSettingsStore(defaults: defaults)
        store.save(ShuffleSeed(rawValue: 8))
        store.save(try weightedSettings())
        store.save(ShuffleOptions())
        #expect(store.seed { otherSeed }.rawValue == 8)
    }
}

@Test func theStoreForPreviewsRemembersWithoutSettingsOnDisk() throws {
    let store = ShuffleSettingsStore.ephemeral(settings: try weightedSettings())
    #expect(store.loadSettings() == (try weightedSettings()))
    store.save(ShuffleSettings.uniform)
    #expect(store.loadSettings() == .uniform)
}

// MARK: - What was chosen last

private let optionsKey = ShuffleSettingsStore.optionsKey

@Test func whatWasChosenLastIsThereAfterARestart() throws {
    try withTemporaryDefaults { defaults in
        let store = ShuffleSettingsStore(defaults: defaults)
        #expect(store.loadOptions() == ShuffleOptions())
        #expect(defaults.object(forKey: optionsKey) == nil, "reading alone writes nothing")

        var options = ShuffleOptions()
        options.remember(try weightedSettings())
        options.limitsRuns = false
        store.save(.uniform)
        store.save(options)
        let restarted = ShuffleSettingsStore(defaults: defaults).loadOptions()
        #expect(restarted == options)
        #expect(restarted.runLimit == 3, "also a number that isn't used now")
        // The saved form is a contract, as for the settings.
        let saved = try #require(defaults.data(forKey: optionsKey))
        #expect(String(decoding: saved, as: UTF8.self)
            == #"{"grouping":"colorLabel","limitsRuns":false,"runLimit":3,"strength":0.3,"version":1}"#)
    }
}

/// Exactly what versions 0.1.4 to 0.1.27 wrote, after their preset Balanced Capture Years, after a
/// preset of the user's own, and after Uniform. They didn't save what was chosen before.
@Test(arguments: [
    (#"{"algorithmVersion":1,"grouping":"captureYear","strategy":"stratified"}"#,
     ShuffleConfiguration.stratified(by: .captureYear), ShuffleGrouping.captureYear),
    (#"{"algorithmVersion":1,"grouping":"kind","runLimit":4,"strategy":"distributed"}"#,
     .distributed(by: .kind, runLimit: ShuffleRunLimit(4)), .kind),
    (#"{"algorithmVersion":1,"strategy":"hierarchical"}"#, .hierarchical(), .folder),
    (#"{"algorithmVersion":1,"strategy":"uniform"}"#, .uniform, .folder),
])
func settingsUpToVersion0126StayAsTheyAre(
    json: String, configuration: ShuffleConfiguration, grouping: ShuffleGrouping
) throws {
    let settings = Data(#"{"configuration":\#(json)}"#.utf8)
    let preset = Data(#"{"id":"6F1B7A3E-0000-4000-8000-000000000001","name":"Trips","settings":{"configuration":{"algorithmVersion":1,"grouping":"colorLabel","runLimit":3,"strategy":"weighted","strength":0.3}}}"#.utf8)
    try withTemporaryDefaults { defaults in
        defaults.set(settings, forKey: settingsKey)
        defaults.set([preset], forKey: "shufflePresets")
        defaults.set(Data("42".utf8), forKey: seedKey)
        let store = ShuffleSettingsStore(defaults: defaults)

        #expect(store.loadSettings().configuration == configuration)
        #expect(store.seed { otherSeed }.rawValue == 42)
        let options = store.loadOptions()
        #expect(options.grouping == grouping)
        #expect(options.settings(for: ShuffleStrategy(configuration)).configuration == configuration)
        #expect(defaults.data(forKey: settingsKey) == settings)
    }
}

/// The settings in use win, whatever else was saved.
@Test func whatIsInUseCountsMoreThanWhatWasChosenBefore() throws {
    try withTemporaryDefaults { defaults in
        let store = ShuffleSettingsStore(defaults: defaults)
        var options = ShuffleOptions()
        options.remember(try weightedSettings())
        store.save(options)
        store.save(ShuffleSettings(configuration: .stratified(by: .kind)))
        #expect(store.loadOptions().settings(for: .weighted).configuration
            == .weighted(by: .kind, strength: try strength(0.3)))
    }
}

@Test(arguments: [
    "not json", "{}",
    #"{"grouping":"colorLabel","limitsRuns":true,"runLimit":3,"strength":0.3,"version":2}"#,
    #"{"grouping":"colorLabel","limitsRuns":true,"runLimit":3,"strength":0.3}"#,
    #"{"grouping":"new","limitsRuns":true,"runLimit":3,"strength":0.3,"version":1}"#,
    #"{"grouping":"colorLabel","limitsRuns":true,"runLimit":0,"strength":0.3,"version":1}"#,
    #"{"grouping":"colorLabel","limitsRuns":true,"runLimit":3,"strength":1.5,"version":1}"#,
])
func whatWasChosenLastCanBeUnreadable(text: String) throws {
    try withTemporaryDefaults { defaults in
        let store = ShuffleSettingsStore(defaults: defaults)
        defaults.set(Data(text.utf8), forKey: optionsKey)
        #expect(store.loadOptions() == ShuffleOptions())
        store.save(ShuffleSettings(configuration: .stratified(by: .kind)))
        #expect(store.loadSettings().configuration == .stratified(by: .kind))
        #expect(store.loadOptions().settings(for: .distributed).configuration == .distributed(by: .kind))
        #expect(defaults.data(forKey: optionsKey) == Data(text.utf8), "reading doesn't replace it")
    }
}
