#if DEBUG
import SwiftUI
import ChidoriDomain

extension PreviewFixtures {
    /// The Photos folder with its subfolders in random order. The order is made up
    /// here, because previews can't wait for an ordering session.
    @MainActor
    static func makeShuffledModel(progress: OrderProgress? = nil) -> AppModel {
        let model = makeModel(includePartialFolders: false)
        model.folderSortOrder = .random
        model.shuffleSettings = ShuffleSettings(configuration: .stratified(by: .folder))
        model.showsSubfolders = true
        model.orderProgress = progress
        if let contents = model.folderContents, let folder = contents.folder,
           let snapshot = try? MediaIDSnapshot(
               population: Population(folderID: folder.id, includesSubfolders: true),
               itemIDs: contents.snapshot.itemIDs.reversed()
           ) {
            model.folderContents = OpenFolderContents(
                folder: folder, snapshot: snapshot, loadedItems: contents.loadedItems)
        }
        return model
    }

    // `!` can't fail here, because both numbers are in range.
    static let shuffleStrength = ShuffleStrength(0.3)!
    static let shuffleRunLimit = ShuffleRunLimit(3)!
}

/// The shuffle settings on their own, where every button only changes the draft.
struct ShuffleSettingsPreview: View {
    private let draft: ShuffleSettingsDraft

    init(_ configuration: ShuffleConfiguration, showsSubfolders: Bool = false) {
        var options = ShuffleOptions()
        options.remember(ShuffleSettings(configuration: configuration))
        draft = ShuffleSettingsDraft(
            strategy: ShuffleStrategy(configuration), options: options,
            seed: ShuffleSeed(rawValue: 13_402_847_659_871_236_011), showsSubfolders: showsSubfolders)
    }

    var body: some View {
        ShuffleSettingsView(
            draft: draft,
            makeSeed: { ShuffleSeed(rawValue: .random(in: 0 ... .max)) },
            onApply: { _ in },
            onCancel: {}
        )
    }
}
#endif
