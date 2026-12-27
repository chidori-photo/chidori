import ChidoriDomain

/// What the user chose last for each option that strategies have. Not built yet.
struct ShuffleOptions: Hashable, Sendable {
    var grouping = ShuffleGrouping.captureYear
    var limitsRuns = false
    var strengthPercent = 0.0
    var runLimit = 1

    func settings(for strategy: ShuffleStrategy) -> ShuffleSettings { .uniform }

    mutating func remember(_ settings: ShuffleSettings) {}
}

extension ShuffleSettingsDraft {
    init(
        strategy: ShuffleStrategy, options: ShuffleOptions, seed: ShuffleSeed, showsSubfolders: Bool,
        isForCollection: Bool = false
    ) {
        self.init(settings: .uniform, seed: seed, showsSubfolders: showsSubfolders)
    }

    var options: ShuffleOptions {
        get { ShuffleOptions() }
        set {}
    }
}

extension ShuffleSettingsStore {
    static let optionsKey = "shuffleOptions"

    func loadOptions() -> ShuffleOptions { ShuffleOptions() }

    func save(_ options: ShuffleOptions) {}
}

extension ShuffleSettingsView {
    init(
        draft: ShuffleSettingsDraft, makeSeed: @escaping () -> ShuffleSeed,
        onApply: @escaping (ShuffleSettingsChange) -> Void, onCancel: @escaping () -> Void
    ) {
        self.init(
            draft: draft, presets: ShufflePresets(), makeSeed: makeSeed, onPresetsChange: { _ in },
            onApply: onApply, onCancel: onCancel)
    }
}

extension ShuffleText {
    static func inUse(_ settings: ShuffleSettings) -> String { "" }
}

extension AppModel {
    var shuffleOptions: ShuffleOptions { ShuffleOptions() }
    var shuffleStrategyInUse: ShuffleStrategy? { nil }
    var balancingFoldersTurnsOnSubfolders: Bool { false }

    func chooseShuffleStrategy(_ strategy: ShuffleStrategy) async {}

    func balanceShuffle(by grouping: ShuffleGrouping) async {}
}
