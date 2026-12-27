// Covers features/browsing/shuffle-settings.feature: what happens to a draft of
// the settings before it is applied.
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

private let seed = ShuffleSeed(rawValue: 42)

private func makeDraft(
    _ configuration: ShuffleConfiguration = .uniform, showsSubfolders: Bool = false
) -> ShuffleSettingsDraft {
    ShuffleSettingsDraft(
        strategy: ShuffleStrategy(configuration),
        options: chosenBefore(ShuffleSettings(configuration: configuration)), seed: seed,
        showsSubfolders: showsSubfolders)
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

private func chosenBefore(_ settings: ShuffleSettings) -> ShuffleOptions {
    var options = ShuffleOptions()
    options.remember(settings)
    return options
}

@Test func aNewDraftShowsTheSettingsInUse() throws {
    for (strategy, configurations) in try examples() {
        for configuration in configurations {
            let draft = makeDraft(configuration)
            #expect(draft.strategy == strategy)
            #expect(draft.settings == ShuffleSettings(configuration: configuration))
            #expect(draft.seed == seed)
            #expect(!draft.hasChanges)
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
        var draft = makeDraft(before)
        draft.strategy = new

        let after = draft.settings.configuration
        #expect(ShuffleStrategy(after) == new)
        if new.hasGrouping {
            // A hierarchical shuffle balances folders, and at first the others do too.
            #expect(after.grouping == before.grouping ?? .folder)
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
    draft.options.grouping = .kind
    draft.options.strengthPercent = 70
    draft.options.limitsRuns = true
    draft.options.runLimit = 4
    #expect(draft.hasChanges)
    // Exactly 0.7, as in saved settings. Even a tiny difference would give another order.
    #expect(draft.settings == ShuffleSettings(
        configuration: .weighted(by: .kind, strength: try strength(0.7), runLimit: try runLimit(4))))
    draft.options.limitsRuns = false
    #expect(draft.settings.configuration == .weighted(by: .kind, strength: try strength(0.7)))
}

@Test func optionsOutOfRangeStayAsTheyWere() throws {
    var draft = makeDraft(.weighted(
        by: .kind, strength: try strength(0.3), runLimit: try runLimit(3)))
    for percent in [-1, 101, Double.nan, .infinity] {
        draft.options.strengthPercent = percent
    }
    for limit in [0, -1, Int.min] {
        draft.options.runLimit = limit
    }
    #expect(draft.options.strengthPercent == 30)
    #expect(draft.options.runLimit == 3)
    #expect(!draft.hasChanges)
}

@Test func strengthsReachBothEnds() throws {
    var draft = makeDraft(.weighted(by: .kind, strength: try strength(0.3)))
    draft.options.strengthPercent = 0
    #expect(draft.settings.configuration == .weighted(by: .kind, strength: try strength(0)))
    draft.options.strengthPercent = 100
    #expect(draft.settings.configuration == .weighted(by: .kind, strength: try strength(1)))
}

@Test func aDraftSaysWhetherItTurnsOnSubfolders() {
    var draft = makeDraft(.stratified(by: .kind))
    #expect(!draft.turnsOnSubfolders)
    draft.options.grouping = .topLevelFolder
    #expect(draft.turnsOnSubfolders)
    draft.strategy = .uniform
    #expect(!draft.turnsOnSubfolders)
    draft.strategy = .hierarchical
    #expect(draft.turnsOnSubfolders)
    draft.reset()
    #expect(!draft.turnsOnSubfolders)
    // They are shown already.
    #expect(!makeDraft(.hierarchical(), showsSubfolders: true).turnsOnSubfolders)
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

/// Another one may count by then, because of a reshuffle that began or failed.
@Test func applyingSendsTheSeedThatIsShown() throws {
    var draft = makeDraft()
    draft.strategy = .hierarchical
    #expect(draft.change == ShuffleSettingsChange(settings: draft.settings, seed: .given(seed)))

    draft.seed = ShuffleSeed(rawValue: .max)
    #expect(draft.change == ShuffleSettingsChange(
        settings: draft.settings, seed: .given(ShuffleSeed(rawValue: .max))))
}

@Test func anotherSeedAloneIsAChange() {
    var draft = makeDraft()
    draft.seed = ShuffleSeed(rawValue: 7)
    #expect(draft.change == ShuffleSettingsChange(
        settings: .uniform, seed: .given(ShuffleSeed(rawValue: 7))))
}

@Test func resettingGoesBackToTheSettingsInUse() throws {
    let options = chosenBefore(try weightedSettings())
    let before = ShuffleSettingsDraft(
        strategy: .uniform, options: options, seed: seed, showsSubfolders: true, isForCollection: true)
    var draft = before
    draft.strategy = .weighted
    draft.options.grouping = .captureDay
    draft.seed = ShuffleSeed(rawValue: 7)
    draft.reset()
    #expect(draft == before)
    #expect(draft.settings == .uniform)
    #expect(draft.seed == seed)
    #expect(!draft.hasChanges)
    draft.strategy = .weighted
    #expect(draft.settings == (try weightedSettings()))
}

/// So Uniform is in use, and the shuffle settings are open.
@Test func anotherStrategyInTheDraftHasTheOptionsChosenLast() throws {
    let options = chosenBefore(try weightedSettings())
    var draft = ShuffleSettingsDraft(strategy: .uniform, options: options, seed: seed, showsSubfolders: true)
    #expect(draft.settings == .uniform)
    for strategy in ShuffleStrategy.allCases {
        draft.strategy = strategy
        #expect(draft.settings == options.settings(for: strategy))
    }
}

@Test func goingBackByHandCountsAsUnchanged() throws {
    var draft = makeDraft(.stratified(by: .kind))
    #expect(!draft.hasChanges)
    draft.strategy = .distributed
    #expect(draft.hasChanges)
    // Going back by hand counts as unchanged too.
    draft.strategy = .stratified
    #expect(!draft.hasChanges)
}
