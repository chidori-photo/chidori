import Foundation

struct ShuffleSettingsStore: Sendable {
    static let settingsKey = "shuffleSettings"
    static let presetsKey = "shufflePresets"

    init(defaults: UserDefaults) {}

    private init() {}

    static func ephemeral(
        settings: ShuffleSettings = .uniform, presets: ShufflePresets = ShufflePresets()
    ) -> Self {
        ShuffleSettingsStore()
    }

    func loadSettings() -> ShuffleSettings { .uniform }
    func save(_ settings: ShuffleSettings) {}
    func loadPresets() -> ShufflePresets { ShufflePresets() }
    func save(_ presets: ShufflePresets) {}
}
