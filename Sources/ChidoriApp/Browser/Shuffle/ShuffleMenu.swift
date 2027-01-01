import SwiftUI
import ChidoriDomain

/// Chooses how the photos are shuffled, beside the sort menu in the grid's toolbar. Its
/// title is the strategy in use.
struct ShuffleMenu: View {
    let model: AppModel
    /// Whether there is room for more than the symbol.
    var showsName = true

    /// VoiceOver takes a menu's name from the picture in its title.
    private static let icon =
        NSImage(systemSymbolName: "shuffle", accessibilityDescription: "Shuffle") ?? NSImage()

    var body: some View {
        let settings = model.shuffleSettings
        let inUse = ShuffleText.inUse(settings)
        Menu {
            ShuffleMenuItems(model: model)
                // The tooltip of a menu, set below, takes those of all its items away. An
                // empty one in between gives them back.
                .help("")
        } label: {
            if showsName {
                Label {
                    Text(ShuffleText.name(ShuffleStrategy(settings.configuration)))
                } icon: {
                    Image(nsImage: Self.icon)
                }
            } else {
                Image(nsImage: Self.icon)
            }
        }
        .disabled(model.isUpdatingSort)
        .help("Shuffle: \(inUse)")
        .accessibilityLabel("Shuffle")
        .accessibilityValue(inUse)
        .accessibilityHint("Chooses how photos are shuffled.")
    }
}

/// Shows the photos in a new random order.
struct ReshuffleButton: View {
    let model: AppModel

    var body: some View {
        Button {
            Task { await model.reshuffleCurrentFolder() }
        } label: {
            // Not two arrows in a circle: those stand for indexing in the folder tree.
            Label("Reshuffle", systemImage: "dice")
        }
        .disabled(model.folderSortOrder != .random || model.isUpdatingSort)
        .help("Reshuffle: show the photos in a new random order")
        .accessibilityLabel("Reshuffle")
        .accessibilityHint("Shows these photos in a new random order, and other folders and smart collections the next time you open them.")
    }
}

/// The items of the shuffle menu: the strategies, what they balance, and the settings.
///
/// A menu item has no hint for VoiceOver. It reads the tooltip instead.
struct ShuffleMenuItems: View {
    let model: AppModel

    var body: some View {
        // Not what is shown: a choice in this menu starts from the one before, even if its order
        // isn't there yet.
        let requested = model.requestedShuffle
        Group {
            ForEach(ShuffleStrategy.allCases, id: \.self) { strategy in
                CheckedItem(ShuffleText.name(strategy), isChecked: strategy == model.shuffleStrategyInUse) {
                    await model.chooseShuffleStrategy(strategy)
                }
                .help(ShuffleText.explanation(
                    strategy, by: requested.options.grouping,
                    turnsOnSubfolders: model.turnsOnSubfolders(requested.options.settings(for: strategy))))
            }
            Divider()
            balanceBy(for: requested.strategy)
            // Uniform has no groups, so there it would only be a riddle below a gray item.
            // Hierarchical has none to choose either, but turns the switch on if it is chosen again.
            if model.balancingFoldersTurnsOnSubfolders, requested.strategy != .uniform {
                // Becomes a gray item. A tooltip alone would come too late for a quick click.
                Text(ShuffleText.balancingTurnsOnSubfolders)
            }
            Divider()
            Button("Shuffle Settings…") {
                Task { await model.openShuffleSettings() }
            }
        }
        .disabled(model.isUpdatingSort)
    }

    @ViewBuilder
    private func balanceBy(for strategy: ShuffleStrategy) -> some View {
        if let reason = ShuffleText.whyNothingToBalance(strategy) {
            // Not a disabled `Menu`: only the items inside it would be gray.
            Button("Balance by") {}
                .off(because: reason)
        } else {
            Menu("Balance by") {
                ForEach(ShuffleGrouping.allCases, id: \.self) { grouping in
                    CheckedItem(ShuffleText.name(grouping), isChecked: grouping == model.shuffleOptions.grouping) {
                        await model.balanceShuffle(by: grouping)
                    }
                    .help(ShuffleText.shuffles(with: strategy))
                }
            }
        }
    }
}

/// A menu item for one of several choices. In a menu, a `Toggle` is an item with a check
/// mark, which macOS draws and VoiceOver reads.
struct CheckedItem: View {
    let name: String
    let isChecked: Bool
    let choose: @MainActor () async -> Void

    init(_ name: String, isChecked: Bool, choose: @escaping @MainActor () async -> Void) {
        self.name = name
        self.isChecked = isChecked
        self.choose = choose
    }

    var body: some View {
        // Choosing the checked one again must not remove its check mark.
        Toggle(name, isOn: Binding(get: { isChecked }, set: { _ in Task { await choose() } }))
    }
}

#if DEBUG
#Preview("Shuffle menu and Reshuffle") {
    let model = PreviewFixtures.makeShuffledModel()
    return VStack(alignment: .leading) {
        ForEach([false, true], id: \.self) { showsName in
            HStack {
                ShuffleMenu(model: model, showsName: showsName)
                ReshuffleButton(model: model)
                    .labelStyle(.iconOnly)
            }
        }
    }
    .menuStyle(.button)
    .buttonStyle(.borderless)
    .padding(24)
}
#endif
