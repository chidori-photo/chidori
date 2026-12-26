import SwiftUI

/// What the window says while chidori opens, if that takes longer than a second.
enum OpeningText: String {
    case updatingCatalog = "Updating your catalog…"
    case openingLibrary = "Opening your library…"
}

/// Fills the window until the library is there.
struct OpeningView: View {
    /// Nil in the first second.
    let text: OpeningText?
    @State private var isTextVisible = false

    var body: some View {
        VStack(spacing: 8) {
            ProgressView()
                .controlSize(.small)
                .accessibilityLabel("Opening your library")
                // The text says it then.
                .accessibilityHidden(text != nil)
            // It has its place from the beginning, so that the spinner doesn't move.
            Text(text?.rawValue ?? " ")
                .opacity(isTextVisible ? 1 : 0)
                .accessibilityHidden(text == nil)
        }
        // `initial` also counts a text that was there before the view.
        .onChange(of: text != nil, initial: true) { _, hasText in
            withAnimation(Motion.fadeIn) { isTextVisible = hasText }
        }
    }
}

#if DEBUG
#Preview("Opening, first second") {
    OpeningView(text: nil).frame(width: 400, height: 200)
}

#Preview("Opening the library") {
    OpeningView(text: .openingLibrary).frame(width: 400, height: 200)
}

#Preview("Updating the catalog") {
    OpeningView(text: .updatingCatalog).frame(width: 400, height: 200)
}
#endif
