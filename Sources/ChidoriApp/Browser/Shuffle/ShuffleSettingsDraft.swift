import ChidoriDomain
import ChidoriServices

struct ShuffleSettingsChange: Hashable, Sendable {
    let settings: ShuffleSettings
    let seed: SeedChoice
}

struct ShuffleSettingsDraft: Equatable, Sendable {
    var strategy = ShuffleStrategy.uniform
    var grouping = ShuffleGrouping.folder
    var strengthPercent = 0.0
    var limitsRuns = false
    var runLimit = 1
    var includesSubfolders = false
    var seedText = ""

    init(settings: ShuffleSettings, seed: ShuffleSeed) {}

    var settings: ShuffleSettings { .uniform }
    var seed: ShuffleSeed? { nil }
    var change: ShuffleSettingsChange? { nil }
    var hasChanges: Bool { false }

    func preset(in presets: ShufflePresets) -> ShufflePreset? { nil }
    mutating func use(_ preset: ShufflePreset) {}
    mutating func use(_ seed: ShuffleSeed) {}
    mutating func reset() {}
}
