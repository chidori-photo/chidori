import Foundation
import ChidoriDomain
import ChidoriServices

/// What the user applied: the settings and the seed, both for the whole app.
struct ShuffleSettingsChange: Hashable, Sendable {
    let settings: ShuffleSettings
    let seed: SeedChoice
}

/// The shuffle settings while the user edits them. Nothing takes effect until
/// `change` is applied.
///
/// The draft remembers an option for every kind there is, but `settings` only
/// takes those that the strategy has. So switching the strategy keeps what still
/// applies, brings the rest back later, and can't make an invalid configuration.
///
/// This is a value, so a view can keep it in `@State`: SwiftUI notices each change
/// and draws the view again.
struct ShuffleSettingsDraft: Equatable, Sendable {
    private let settingsInUse: ShuffleSettings
    private let seedInUse: ShuffleSeed
    /// Whether the photos of subfolders are shown already.
    private let showsSubfolders: Bool

    var strategy = ShuffleStrategy.uniform
    /// Balancing by year makes sense in any folder, unlike balancing folders, which
    /// needs those in subfolders. So it is what a user sees first.
    var grouping = ShuffleGrouping.captureYear
    // `!` crashes on nil. Here it can't be nil, because both numbers are in range.
    private var strength = ShuffleStrength(0.5)!
    var limitsRuns = false
    private var limit = ShuffleRunLimit(2)!
    var seed: ShuffleSeed
    /// The preset chosen last. Tells apart presets with the same settings.
    private var chosenPreset: ShufflePreset.ID?

    init(settings: ShuffleSettings, seed: ShuffleSeed, showsSubfolders: Bool) {
        settingsInUse = settings
        seedInUse = seed
        self.showsSubfolders = showsSubfolders
        self.seed = seed
        use(settings)
    }

    // MARK: - Options

    /// The strength from 0 to 100, in whole percent. Ignores any other number.
    var strengthPercent: Double {
        get { (strength.value * 100).rounded() }
        set {
            // Dividing a whole number gives exactly the value that "0.3" has.
            // Another way to 0.3 might miss it by a tiny bit and change the order.
            guard let new = ShuffleStrength(newValue.rounded() / 100) else { return }
            strength = new
        }
    }

    /// The most photos in a row from one group. Ignores numbers below 1.
    var runLimit: Int {
        get { limit.value }
        set { limit = ShuffleRunLimit(newValue) ?? limit }
    }

    // MARK: - Result

    /// The settings with exactly the options that the strategy has.
    var settings: ShuffleSettings {
        let limit = limitsRuns ? limit : nil
        let configuration: ShuffleConfiguration = switch strategy {
        case .uniform: .uniform
        case .stratified: .stratified(by: grouping, runLimit: limit)
        case .weighted: .weighted(by: grouping, strength: strength, runLimit: limit)
        case .distributed: .distributed(by: grouping, runLimit: limit)
        case .hierarchical: .hierarchical(runLimit: limit)
        }
        return ShuffleSettings(configuration: configuration)
    }

    /// Whether applying the draft also turns on Show Photos in Subfolders.
    var turnsOnSubfolders: Bool {
        settings.needsSubfolders && !showsSubfolders
    }

    /// What to apply. Also counts without changes, because photos may be shown in
    /// another sort order. In random order, the app does nothing with it then.
    var change: ShuffleSettingsChange {
        // Not `.kept`: a reshuffle can begin or fail while the settings are open, and then
        // that would be another seed than the one shown.
        ShuffleSettingsChange(settings: settings, seed: .given(seed))
    }

    /// Whether something differs from what is in use.
    var hasChanges: Bool {
        settings != settingsInUse || seed != seedInUse
    }

    // MARK: - Changing everything at once

    /// The preset that the draft shows, or nil if none has these settings.
    func preset(in presets: ShufflePresets) -> ShufflePreset? {
        let chosen = presets.all.first { $0.id == chosenPreset }
        return chosen?.settings == settings ? chosen : presets.preset(matching: settings)
    }

    /// Takes over the settings of a preset. The seed isn't part of it and stays.
    mutating func use(_ preset: ShufflePreset) {
        use(preset.settings)
        chosenPreset = preset.id
    }

    /// Saves the settings as a new preset, which is then the chosen one, also if an
    /// older preset has the same settings. `inout` changes the caller's presets.
    mutating func savePreset(
        as name: String, in presets: inout ShufflePresets
    ) throws(ShufflePresetNameProblem) {
        use(.named(try presets.save(settings, as: name)))
    }

    /// Goes back to the settings and the seed that are in use.
    mutating func reset() {
        self = ShuffleSettingsDraft(settings: settingsInUse, seed: seedInUse, showsSubfolders: showsSubfolders)
    }

    /// Options that `settings` doesn't have stay as they are.
    private mutating func use(_ settings: ShuffleSettings) {
        strategy = ShuffleStrategy(settings.configuration)
        switch settings.configuration {
        case .uniform:
            break
        case let .stratified(grouping, limit), let .distributed(grouping, limit):
            self.grouping = grouping
            use(limit)
        case let .weighted(grouping, strength, limit):
            self.grouping = grouping
            self.strength = strength
            use(limit)
        case let .hierarchical(limit):
            // What it balances, so that another strategy continues with folders.
            grouping = .folder
            use(limit)
        }
    }

    private mutating func use(_ limit: ShuffleRunLimit?) {
        limitsRuns = limit != nil
        self.limit = limit ?? self.limit
    }
}

extension ShuffleSeed {
    /// Reads a seed as the user typed or pasted it: digits, with spaces or line
    /// breaks around them at most.
    ///
    /// `UInt64` alone would also take "+5" and "-0", which aren't what the message
    /// for invalid seeds asks for.
    init?(typed text: String) {
        let digits = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard digits.allSatisfy({ ("0"..."9").contains($0) }), let number = UInt64(digits) else {
            return nil
        }
        self.init(rawValue: number)
    }
}
