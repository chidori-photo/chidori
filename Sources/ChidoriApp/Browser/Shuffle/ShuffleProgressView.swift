import SwiftUI

/// Says that a random order is being worked out, and lets the user give it up.
///
/// How far it is isn't shown: the steps take very different times, so a bar would
/// jump.
struct ShuffleProgressView: View {
    let model: AppModel

    var body: some View {
        HStack(spacing: 8) {
            ProgressView()
                .controlSize(.small)
                // The text says it already.
                .accessibilityHidden(true)
            Text(ShuffleText.progress)
                .font(.callout)
            Button("Cancel") {
                Task { await model.cancelShuffle() }
            }
                .controlSize(.small)
                .keyboardShortcut(.cancelAction)
                .help("Stop shuffling (Esc)")
                .accessibilityLabel("Cancel Shuffling")
                .accessibilityHint("Stops shuffling.")
        }
        // VoiceOver reads the text and the button as parts of one group.
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Shuffle progress")
    }
}

#if DEBUG
#Preview("Shuffling") {
    ShuffleProgressView(model: PreviewFixtures.makeShuffledModel(showsProgress: true))
        .padding(24)
}
#endif
