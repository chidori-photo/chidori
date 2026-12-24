import SwiftUI

extension View {
    /// A frame around a button that is chosen or on, which shows that without color.
    ///
    /// Blue would mean the selection or the suggested action.
    func chosenFrame(_ isChosen: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: 5)
        return background(isChosen ? AnyShapeStyle(.primary.opacity(0.12)) : AnyShapeStyle(.clear), in: shape)
            .overlay { shape.strokeBorder(.primary.opacity(isChosen ? 0.75 : 0), lineWidth: 1.5) }
            .contentShape(shape)
    }
}
