import SwiftUI

/// Says over the upper edge of the grid how many new photos are above, and goes to its start.
/// Without any, there is nothing. It moves no photo (The Still Photos Rule in
/// docs/design/grid.md).
///
/// A view of its own, so that SwiftUI updates only this one while the number grows.
struct NewPhotosButton: View {
    let model: AppModel

    var body: some View {
        let count = model.newPhotosAbove
        VStack {
            if count > 0 {
                Button { model.showStart() } label: {
                    Label(Self.text(count), systemImage: "arrow.up")
                        .font(.role(.explanation))
                        .monospacedDigit()
                        .padding(.horizontal, 12)
                        .frame(height: 28)
                        // Glass alone takes on the color of a photo: white text over a white
                        // one has a contrast of 2.0:1. With this much, it has 5.2:1.
                        .background(Color(nsColor: .windowBackgroundColor).opacity(0.5), in: .capsule)
                        .glassEffect()
                        .contentShape(.capsule)
                }
                .buttonStyle(.plain)
                // The photos keep the keyboard, and Home does the same.
                .focusable(false)
                .help("Go to the start of the grid")
                .padding(.top, 8)
                .transition(.slidingOverPhotos)
            }
        }
        // As wide as the grid, or the clip would cut off the edge of the glass.
        .frame(maxWidth: .infinity)
        // Only for coming and going: another number is there at once.
        .animation(Motion.isReduced() ? nil : Motion.overPhotos(isLeaving: count == 0), value: count > 0)
        // It comes from behind the messages or the window's toolbar, whose title must stay readable.
        .clipShape(BelowUpperEdge())
        .onChange(of: count) { old, new in
            // Only the first number is news. It can grow several times a second.
            if old == 0 {
                Announcement.post(Self.text(new))
            }
        }
    }

    /// Videos count as photos here, as in "Show Photos in Subfolders" and in the filter bar.
    static func text(_ count: Int) -> String {
        "\(count.formatted()) new \(count == 1 ? "photo" : "photos") above"
    }
}

#if DEBUG
#Preview("New photos above") {
    let model = PreviewFixtures.makeModel()
    model.newPhotosAbove = 1_012
    return NewPhotosButton(model: model)
        .frame(width: 400, height: 60)
}
#endif
