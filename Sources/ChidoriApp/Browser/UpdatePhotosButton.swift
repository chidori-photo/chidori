import SwiftUI
import ChidoriDomain

/// Update for the open smart collection, in the place that Show Photos in Subfolders has for a
/// folder, and for a filtered folder in the filter bar, beside the number of photos. It can only be pressed if the photos are no longer those that fit, and says how many.
struct UpdatePhotosButton: View {
    let model: AppModel

    @FocusState private var hasKeyboard: Bool

    private var state: String { FitText.state(model.collections.comparison.fit) }

    var body: some View {
        Button {
            Task { await model.updatePhotos() }
        } label: {
            // One arrow. Two in a circle stand for indexing in the folder tree.
            Label(FitText.update, systemImage: "arrow.clockwise")
                .labelStyle(.iconOnly)
                // The same as the switch, so that nothing moves.
                .frame(width: 26, height: 22)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(!model.canUpdatePhotos)
        .focused($hasKeyboard)
        .help("\(FitText.update): \(state)")
        .accessibilityLabel(FitText.update)
        .accessibilityValue(state)
        .onChange(of: model.canUpdatePhotos) { _, canUpdate in
            // It is off after an update. The user goes on with the photos.
            if !canUpdate, hasKeyboard {
                model.panels?.barWithKeyboardDidHide()
            }
        }
    }
}

#if DEBUG
#Preview("Nothing and something to update") {
    let model = PreviewFixtures.makeOpenCollectionModel(changes: FitChanges(leavingCount: 3, arrivingCount: 12))
    return HStack {
        UpdatePhotosButton(model: PreviewFixtures.makeOpenCollectionModel())
        UpdatePhotosButton(model: model)
    }
    .padding()
}
#endif
