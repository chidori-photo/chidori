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
/// The draft has an option for every kind there is, but `settings` only takes those
/// that the strategy has. So switching the strategy keeps what still applies, brings the
/// rest back later, and can't make an invalid configuration.
///
/// This is a value, so a view can keep it in `@State`: SwiftUI notices each change
/// and draws the view again.
struct ShuffleSettingsDraft: Equatable, Sendable {
    private let strategyInUse: ShuffleStrategy
    private let optionsInUse: ShuffleOptions
    private let seedInUse: ShuffleSeed
    /// Whether the photos of subfolders are shown already.
    private let showsSubfolders: Bool
    /// Whether a smart collection is open. Only the explanations differ.
    let isForCollection: Bool

    var strategy: ShuffleStrategy
    var options: ShuffleOptions
    var seed: ShuffleSeed

    /// - Parameter options: What the user chose last, also for the options that `strategy` doesn't have.
    init(
        strategy: ShuffleStrategy, options: ShuffleOptions, seed: ShuffleSeed, showsSubfolders: Bool,
        isForCollection: Bool = false
    ) {
        strategyInUse = strategy
        optionsInUse = options
        seedInUse = seed
        self.showsSubfolders = showsSubfolders
        self.isForCollection = isForCollection
        self.strategy = strategy
        self.options = options
        self.seed = seed
    }

    /// The settings with exactly the options that the strategy has.
    var settings: ShuffleSettings {
        options.settings(for: strategy)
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
        settings != optionsInUse.settings(for: strategyInUse) || seed != seedInUse
    }

    /// Goes back to the settings and the seed that are in use.
    mutating func reset() {
        self = ShuffleSettingsDraft(
            strategy: strategyInUse, options: optionsInUse, seed: seedInUse, showsSubfolders: showsSubfolders,
            isForCollection: isForCollection)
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
