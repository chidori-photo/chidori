import SwiftUI

/// Says that an order is being worked out, and lets the user give it up.
///
/// How far it is isn't shown: the steps take very different times, so a bar would
/// jump.
struct OrderProgressView: View {
    let model: AppModel
    let progress: OrderProgress

    var body: some View {
        HStack(spacing: 8) {
            ProgressView()
                .controlSize(.small)
                // The text says it already.
                .accessibilityHidden(true)
            Text(progress.text)
                .font(.callout)
            Button("Cancel") {
                Task { await model.cancelOrder() }
            }
                .controlSize(.small)
                .keyboardShortcut(.cancelAction)
                .help(progress.cancelHelp)
                .accessibilityLabel(progress.cancel)
                .accessibilityHint("Keeps the photos as they are.")
        }
        // VoiceOver reads the text and the button as parts of one group.
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Progress")
    }
}

#if DEBUG
#Preview("Shuffling") {
    OrderProgressView(model: PreviewFixtures.makeShuffledModel(progress: .shuffling), progress: .shuffling)
        .padding(24)
}

#Preview("Sorting") {
    OrderProgressView(model: PreviewFixtures.makeShuffledModel(progress: .sorting), progress: .sorting)
        .padding(24)
}
#endif
