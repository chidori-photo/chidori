#if DEBUG
import SwiftUI
import ChidoriDomain

extension PreviewFixtures {
    // `!` can't fail here, because both numbers are in range.
    static let shuffleStrength = ShuffleStrength(0.3)!
    static let shuffleRunLimit = ShuffleRunLimit(3)!

    /// Two presets that the user named, and one that can't be read.
    static func shufflePresets() -> ShufflePresets {
        var presets = ShufflePresets(unreadable: [Data("damaged".utf8)])
        // `try?` ignores an error. A name that is refused would only be missing here.
        _ = try? presets.save(
            ShuffleSettings(
                configuration: .distributed(by: .captureDay), includesSubfolders: true),
            as: "Trips")
        _ = try? presets.save(
            ShuffleSettings(
                configuration: .weighted(
                    by: .colorLabel, strength: shuffleStrength, runLimit: shuffleRunLimit),
                includesSubfolders: false),
            as: "Favorites from Every Label")
        return presets
    }
}

/// The shuffle settings with an owner that remembers presets until the preview
/// closes, so saving, renaming and deleting can be tried out.
struct ShuffleSettingsPreview: View {
    private let draft: ShuffleSettingsDraft
    @State private var presets: ShufflePresets

    init(
        _ configuration: ShuffleConfiguration,
        includesSubfolders: Bool = false,
        seedText: String? = nil,
        presets: ShufflePresets = ShufflePresets()
    ) {
        var draft = ShuffleSettingsDraft(
            settings: ShuffleSettings(
                configuration: configuration, includesSubfolders: includesSubfolders),
            seed: ShuffleSeed(rawValue: 13_402_847_659_871_236_011))
        if let seedText { draft.seedText = seedText }
        self.draft = draft
        _presets = State(initialValue: presets)
    }

    var body: some View {
        ShuffleSettingsView(
            draft: draft,
            presets: presets,
            makeSeed: { ShuffleSeed(rawValue: .random(in: 0 ... .max)) },
            onPresetsChange: { presets = $0 },
            onApply: { _ in },
            onCancel: {}
        )
    }
}
#endif
