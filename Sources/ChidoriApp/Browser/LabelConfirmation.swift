import SwiftUI

extension View {
    /// Asks before a color label goes to many photos. The menus only set what to ask
    /// in `model`.
    func confirmsLabels(model: AppModel) -> some View {
        confirmationDialog(
            model.labelToConfirm?.title(model.labelText) ?? "",
            // The dialog wants a Bool; showing it means there is a label.
            isPresented: Binding(
                get: { model.labelToConfirm != nil },
                set: { if !$0 { model.labelToConfirm = nil } }
            ),
            presenting: model.labelToConfirm
        ) { label in
            ConfirmLabelButton(model: model, label: label)
        } message: { _ in
            Text("This replaces the color labels they have now.")
        }
    }
}

/// The button that sets the label. A view of its own, so that a test can press it without a
/// dialog on the screen.
struct ConfirmLabelButton: View {
    let model: AppModel
    let label: AppModel.LabelToConfirm

    var body: some View {
        Button(label.label == nil ? "Remove Color Labels" : "Set Color Label") {
            // At once, so that quitting right after it waits for it.
            Task.immediate { await model.confirmLabel(label) }
        }
    }
}
