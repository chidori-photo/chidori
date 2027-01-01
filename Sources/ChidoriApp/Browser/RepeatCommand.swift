import SwiftUI

extension AppModel {
    /// Gives these photos what the user gave to others. It does nothing yet.
    func repeatLastChange(_ change: RepeatableChange?, for photos: PhotosMeant) {}
}

/// Edit > Repeat. No menu has it yet.
struct RepeatMenuItem: View {
    let model: AppModel

    var body: some View {
        Button("Repeat") {}
            .disabled(true)
    }
}
