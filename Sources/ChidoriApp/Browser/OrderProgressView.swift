import SwiftUI

/// Says that a folder is opening or an order is being worked out, and lets the user give
/// it up. It fades in, because it appears by itself, a while after the user did something.
///
/// How far it is isn't shown: the steps take very different times, so a bar would
/// jump.
struct OrderProgressView: View {
    let model: AppModel
    let progress: OrderProgress
    @State private var isVisible = false

    var body: some View {
        HStack(spacing: 8) {
            ProgressView()
                .controlSize(.small)
                // The text says it already.
                .accessibilityHidden(true)
            Text(progress.text)
                .font(.role(.explanation))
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
        .opacity(isVisible ? 1 : 0)
        // Only this changes in the animation. The photos below a message don't slide.
        .onAppear {
            withAnimation(Motion.fadeIn) { isVisible = true }
        }
    }
}

#if DEBUG
#Preview("Shuffling") {
    OrderProgressView(model: PreviewFixtures.makeShuffledModel(progress: .shuffling), progress: .shuffling)
        .padding(24)
}

#Preview("Opening a folder") {
    OrderProgressView(model: PreviewFixtures.makeModel(), progress: .opening)
        .padding(24)
}

#Preview("Sorting") {
    OrderProgressView(model: PreviewFixtures.makeShuffledModel(progress: .sorting), progress: .sorting)
        .padding(24)
}
#endif
