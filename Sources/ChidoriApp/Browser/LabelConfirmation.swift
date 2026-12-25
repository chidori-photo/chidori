import SwiftUI

extension View {
    /// Asks before a color label goes to many photos. The menus only set what to ask
    /// in `model`.
    func confirmsLabels(model: AppModel) -> some View {
        confirmationDialog(
            model.labelToConfirm?.title ?? "",
            // The dialog wants a Bool; showing it means there is a label.
            isPresented: Binding(
                get: { model.labelToConfirm != nil },
                set: { if !$0 { model.labelToConfirm = nil } }
            ),
            presenting: model.labelToConfirm
        ) { label in
            Button(label.label == nil ? "Remove Color Labels" : "Set Color Label") {
                // At once, so that quitting right after it waits for it.
                Task.immediate { await model.confirmLabel(label) }
            }
        } message: { _ in
            Text("This replaces the color labels they have now.")
        }
    }
}
