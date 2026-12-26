import SwiftUI

/// Show Photos in Subfolders in the grid's toolbar: a symbol, filled and in a frame while
/// it is on.
struct SubfolderSwitch: View {
    let model: AppModel

    var body: some View {
        // It goes on or off once the photos are there, not when it is pressed.
        Toggle(isOn: Binding(
            // Folders keep it as it is.
            get: { model.showsSubfolders && model.canShowSubfolders },
            set: { shows in Task { await model.setShowsSubfolders(shows) } }
        )) {
            Label(FolderSortText.showsSubfolders, systemImage: "folder")
        }
        .toggleStyle(FramedToggleStyle())
        .disabled(model.isUpdatingSort || !model.canShowSubfolders)
        .help(FolderSortText.showsSubfolders)
        .accessibilityHint(FolderSortText.showsSubfoldersHint)
    }
}

/// A `ToggleStyle` says how a toggle looks. VoiceOver still reads it as one, with its state.
private struct FramedToggleStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button {
            configuration.isOn.toggle()
        } label: {
            configuration.label
                .labelStyle(.iconOnly)
                .symbolVariant(configuration.isOn ? .fill : .none)
                .frame(width: 26, height: 22)
                .chosenFrame(configuration.isOn)
        }
        .buttonStyle(.plain)
    }
}

#if DEBUG
#Preview("Off and on") {
    HStack {
        SubfolderSwitch(model: PreviewFixtures.makeModel())
        SubfolderSwitch(model: PreviewFixtures.makeShuffledModel())
    }
    .padding()
}
#endif
