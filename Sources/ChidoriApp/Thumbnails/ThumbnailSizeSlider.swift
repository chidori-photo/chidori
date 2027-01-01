import SwiftUI

/// Goes from the smallest thumbnails on the left to the largest, with one stop for each
/// number of columns.
///
/// The number of stops follows the width of the grid. This is a view of its own, so that
/// SwiftUI updates nothing else in the toolbar while the window is resized.
struct ThumbnailSizeSlider: View {
    let model: AppModel

    var body: some View {
        let choices = model.columnChoices
        // Larger thumbnails are to the right, and that means fewer columns. So the
        // slider counts them below zero.
        Slider(
            value: Binding(
                get: { -Double(model.gridRow.columns) },
                set: { model.chooseColumns(Int(-$0.rounded())) }
            ),
            // SwiftUI stops the app for a range without a step in it, as there would be
            // before the grid has a width.
            in: -Double(max(choices.upperBound, choices.lowerBound + 1))...(-Double(choices.lowerBound)),
            step: 1
        )
        // Blue belongs to the selection and the suggested action (The Single Live Blue Rule).
        .tint(.gray)
        .disabled(!model.canChooseThumbnailSize)
        .help("Thumbnail size")
        .accessibilityLabel("Thumbnail size")
        .accessibilityValue("\(Int(model.gridRow.side)) points")
    }
}

#if DEBUG
#Preview("Thumbnail size") {
    let model = PreviewFixtures.makeModel()
    model.gridWidth = 1_180
    return ThumbnailSizeSlider(model: model)
        .frame(width: 160)
        .padding()
}
#endif
