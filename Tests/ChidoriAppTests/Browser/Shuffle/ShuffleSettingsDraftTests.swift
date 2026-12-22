// Covers features/browsing/shuffle-settings.feature: what happens to a draft of
// the settings before it is applied.
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

private let seed = ShuffleSeed(rawValue: 42)

private func makeDraft(
    _ configuration: ShuffleConfiguration = .uniform, includesSubfolders: Bool = false
) -> ShuffleSettingsDraft {
    ShuffleSettingsDraft(
        settings: ShuffleSettings(
            configuration: configuration, includesSubfolders: includesSubfolders),
        seed: seed)
}

/// Every strategy with all of its options set, and without a limit on runs.
private func examples() throws -> [ShuffleStrategy: [ShuffleConfiguration]] {
    let third = try strength(0.3)
    let three = try runLimit(3)
    return [
        .uniform: [.uniform],
        .stratified: [
            .stratified(by: .colorLabel, runLimit: three), .stratified(by: .colorLabel),
        ],
        .weighted: [
            .weighted(by: .colorLabel, strength: third, runLimit: three),
            .weighted(by: .colorLabel, strength: third),
        ],
        .distributed: [
            .distributed(by: .colorLabel, runLimit: three), .distributed(by: .colorLabel),
        ],
        .hierarchical: [.hierarchical(runLimit: three), .hierarchical()],
    ]
}

private func runLimit(of configuration: ShuffleConfiguration) -> ShuffleRunLimit? {
    switch configuration {
    case .uniform: nil
    case let .stratified(_, limit), let .weighted(_, _, limit), let .distributed(_, limit),
        let .hierarchical(limit):
        limit
    }
}

@Test func aNewDraftShowsTheSettingsInUse() throws {
    for (strategy, configurations) in try examples() {
        for configuration in configurations {
            for includesSubfolders in [false, true] {
                let draft = makeDraft(configuration, includesSubfolders: includesSubfolders)
                #expect(draft.strategy == strategy)
                #expect(draft.settings == ShuffleSettings(
                    configuration: configuration, includesSubfolders: includesSubfolders))
                #expect(draft.seed == seed)
                #expect(!draft.hasChanges)
            }
        }
    }
}

@Test func eachStrategyShowsItsOwnOptions() {
    func options(_ strategy: ShuffleStrategy) -> [Bool] {
        [strategy.hasGrouping, strategy.hasStrength, strategy.hasRunLimit]
    }
    #expect(options(.uniform) == [false, false, false])
    #expect(options(.stratified) == [true, false, true])
    #expect(options(.weighted) == [true, true, true])
    #expect(options(.distributed) == [true, false, true])
    #expect(options(.hierarchical) == [false, false, true])
}

@Test(arguments: ShuffleStrategy.allCases, ShuffleStrategy.allCases)
func anotherStrategyKeepsSharedOptions(from old: ShuffleStrategy, to new: ShuffleStrategy) throws {
    let examples = try examples()
    for before in try #require(examples[old]) {
        var draft = makeDraft(before, includesSubfolders: true)
        draft.strategy = new

        let after = draft.settings.configuration
        #expect(ShuffleStrategy(after) == new)
        #expect(draft.settings.includesSubfolders)
        if new.hasGrouping {
            // A hierarchical shuffle balances folders; a uniform one nothing yet.
            #expect(after.grouping == before.grouping ?? .captureYear)
        }
        if new.hasRunLimit {
            #expect(runLimit(of: after) == runLimit(of: before))
        }
        if case let .weighted(_, strength, _) = after {
            #expect(strength.value == (old == .weighted ? 0.3 : 0.5))
        }

        // Going back restores everything, also what `new` doesn't have.
        draft.strategy = old
        #expect(draft.settings.configuration == before)
        #expect(!draft.hasChanges)
    }
}

@Test func optionsSetInTheDraftAreInItsSettings() throws {
    var draft = makeDraft()
    draft.strategy = .weighted
    draft.grouping = .kind
    draft.strengthPercent = 70
    draft.limitsRuns = true
    draft.runLimit = 4
    draft.includesSubfolders = true
    #expect(draft.hasChanges)
    // Exactly 0.7, as in a preset. Even a tiny difference would give another order.
    #expect(draft.settings == ShuffleSettings(
        configuration: .weighted(by: .kind, strength: try strength(0.7), runLimit: try runLimit(4)),
        includesSubfolders: true))
    draft.limitsRuns = false
    #expect(draft.settings.configuration == .weighted(by: .kind, strength: try strength(0.7)))
}

@Test func optionsOutOfRangeStayAsTheyWere() throws {
    var draft = makeDraft(.weighted(
        by: .kind, strength: try strength(0.3), runLimit: try runLimit(3)))
    for percent in [-1, 101, Double.nan, .infinity] {
        draft.strengthPercent = percent
    }
    for limit in [0, -1, Int.min] {
        draft.runLimit = limit
    }
    #expect(draft.strengthPercent == 30)
    #expect(draft.runLimit == 3)
    #expect(!draft.hasChanges)
}

@Test func strengthsReachBothEnds() throws {
    var draft = makeDraft(.weighted(by: .kind, strength: try strength(0.3)))
    draft.strengthPercent = 0
    #expect(draft.settings.configuration == .weighted(by: .kind, strength: try strength(0)))
    draft.strengthPercent = 100
    #expect(draft.settings.configuration == .weighted(by: .kind, strength: try strength(1)))
}

@Test func balancingFoldersDoesNotTurnSubfoldersOn() {
    var draft = makeDraft(.stratified(by: .kind))
    draft.grouping = .folder
    #expect(draft.settings.hasOnlyOneFolderToBalance)
    #expect(!draft.settings.includesSubfolders)
    #expect(draft.hasChanges)
    draft.includesSubfolders = true
    #expect(!draft.settings.hasOnlyOneFolderToBalance)
}

@Test(arguments: [
    ("0", UInt64.min), ("18446744073709551615", .max), ("7", 7),
    // Copied together with a space or line break.
    (" 7\n", 7), ("007", 7),
])
func seedsThatCanBeTyped(text: String, number: UInt64) {
    #expect(ShuffleSeed(typed: text) == ShuffleSeed(rawValue: number))
}

@Test(arguments: [
    "", " ", "18446744073709551616", "99999999999999999999999", "-1", "-0", "+5", "1.5", "1,000",
    "1 000", "1e3", "0x10", "twelve", "٣",
])
func seedsThatCannotBeTyped(text: String) {
    #expect(ShuffleSeed(typed: text) == nil)
}

@Test func theMessageForSeedsNamesBothLimits() {
    #expect(ShuffleText.seedProblem
        == "Enter a whole number from 0 to 18446744073709551615.")
}

@Test func applyingKeepsTheSeedUnlessItWasChanged() throws {
    var draft = makeDraft()
    draft.strategy = .hierarchical
    #expect(draft.change == ShuffleSettingsChange(settings: draft.settings, seed: .kept))

    draft.seed = ShuffleSeed(rawValue: .max)
    #expect(draft.change == ShuffleSettingsChange(
        settings: draft.settings, seed: .given(ShuffleSeed(rawValue: .max))))

    // The number it had is no change, however it got there.
    draft.seed = seed
    #expect(draft.change.seed == .kept)
}

@Test func anotherSeedAloneIsAChange() {
    var draft = makeDraft()
    draft.seed = ShuffleSeed(rawValue: 7)
    #expect(draft.change == ShuffleSettingsChange(
        settings: .uniform, seed: .given(ShuffleSeed(rawValue: 7))))
}

@Test func resettingGoesBackToTheSettingsInUse() throws {
    let inUse = try weightedSettings()
    var draft = ShuffleSettingsDraft(settings: inUse, seed: seed)
    draft.strategy = .uniform
    draft.grouping = .captureDay
    draft.includesSubfolders = false
    draft.seed = ShuffleSeed(rawValue: 7)
    draft.reset()
    #expect(draft == ShuffleSettingsDraft(settings: inUse, seed: seed))
    #expect(draft.settings == inUse)
    #expect(draft.seed == seed)
    #expect(!draft.hasChanges)
}

@Test func usingAPresetReplacesTheSettingsButNotTheSeed() throws {
    var presets = ShufflePresets()
    let trips = try presets.save(try weightedSettings(), as: "Trips")
    var draft = makeDraft(.distributed(by: .kind))
    draft.seed = ShuffleSeed(rawValue: 7)
    #expect(draft.preset(in: presets) == nil)

    draft.use(.named(trips))
    #expect(draft.settings == trips.settings)
    #expect(draft.seed == ShuffleSeed(rawValue: 7))
    #expect(draft.preset(in: presets) == .named(trips))

    // Changing the draft leaves the preset alone, and the draft isn't it anymore.
    draft.strengthPercent = 80
    #expect(draft.preset(in: presets) == nil)
    #expect(presets.named == [trips])
}

@Test func presetsWithTheSameSettingsCanBothBeChosen() throws {
    var presets = ShufflePresets()
    let first = try presets.save(.uniform, as: "Plain")
    let second = try presets.save(.uniform, as: "Also Plain")
    var draft = makeDraft(.hierarchical())
    draft.use(.named(second))
    #expect(draft.preset(in: presets) == .named(second))

    try presets.rename(second.id, to: "Renamed")
    #expect(draft.preset(in: presets)?.name == "Renamed")
    // Deleting it leaves the settings, which another preset also has.
    presets.delete(second.id)
    presets.delete(first.id)
    #expect(draft.settings == .uniform)
    #expect(draft.preset(in: presets) == .builtIn(.uniform))
}

@Test func aPresetWithoutALimitKeepsTheNumberForLater() throws {
    var draft = makeDraft(.stratified(by: .kind, runLimit: try runLimit(3)))
    draft.use(.builtIn(.balancedCaptureYears))
    #expect(draft.settings.configuration == .stratified(by: .captureYear))
    #expect(draft.settings.includesSubfolders)
    draft.limitsRuns = true
    #expect(draft.runLimit == 3)
}

@Test func goingBackByHandCountsAsUnchanged() throws {
    var draft = makeDraft(.stratified(by: .kind))
    #expect(!draft.hasChanges)
    #expect(draft.change == ShuffleSettingsChange(settings: draft.settings, seed: .kept))
    draft.strategy = .distributed
    #expect(draft.hasChanges)
    // Going back by hand counts as unchanged too.
    draft.strategy = .stratified
    #expect(!draft.hasChanges)
}

@Test func aPresetWithoutSubfoldersTurnsThemOff() {
    var draft = makeDraft(.hierarchical(), includesSubfolders: true)
    draft.use(.builtIn(.uniform))
    #expect(draft.settings == .uniform)
}

@Test func aPresetKeepsOptionsThatItDoesNotHaveForLater() throws {
    var draft = makeDraft(.stratified(by: .kind, runLimit: try runLimit(3)))
    draft.use(.builtIn(.uniform))
    draft.strategy = .stratified
    #expect(draft.settings.configuration == .stratified(by: .kind, runLimit: try runLimit(3)))
}

@Test func aSavedPresetIsTheChosenOne() throws {
    // Has the settings of a built-in preset, which would be found first.
    var draft = makeDraft(.uniform)
    var presets = ShufflePresets()
    try draft.savePreset(as: "Plain", in: &presets)
    let saved = try #require(presets.named.first)
    #expect(saved.settings == .uniform)
    #expect(draft.preset(in: presets) == .named(saved))

    // A name that is refused changes nothing.
    let before = (draft, presets)
    #expect(throws: ShufflePresetNameProblem.taken(by: "Plain")) {
        try draft.savePreset(as: "plain", in: &presets)
    }
    #expect(draft == before.0)
    #expect(presets == before.1)
}
