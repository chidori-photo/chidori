#if DEBUG
import SwiftUI
import ChidoriDomain

extension PreviewFixtures {
    /// The Photos folder with its subfolders in random order. The order is made up
    /// here, because previews can't wait for an ordering session.
    @MainActor
    static func makeShuffledModel(showsProgress: Bool = false) -> AppModel {
        let model = makeModel(includePartialFolders: false)
        model.folderSortOrder = .random
        model.shuffleSettings = BuiltInShufflePreset.balancedFolders.settings
        model.showsShuffleProgress = showsProgress
        if let contents = model.folderContents,
           let snapshot = try? MediaIDSnapshot(
               population: Population(folderID: contents.folder.id, includesSubfolders: true),
               itemIDs: contents.snapshot.itemIDs.reversed()
           ) {
            model.folderContents = OpenFolderContents(
                folder: contents.folder, snapshot: snapshot, loadedItems: contents.loadedItems)
        }
        return model
    }

    // `!` can't fail here, because both numbers are in range.
    static let shuffleStrength = ShuffleStrength(0.3)!
    static let shuffleRunLimit = ShuffleRunLimit(3)!

    /// Two presets that the user named.
    static func shufflePresets() -> ShufflePresets {
        var presets = ShufflePresets()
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
        presets: ShufflePresets = ShufflePresets()
    ) {
        draft = ShuffleSettingsDraft(
            settings: ShuffleSettings(
                configuration: configuration, includesSubfolders: includesSubfolders),
            seed: ShuffleSeed(rawValue: 13_402_847_659_871_236_011))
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
