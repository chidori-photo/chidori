import AppKit
import SwiftUI
import ChidoriDomain

/// A key that rates photos.
struct RatingKey: Equatable {
    let rating: Rating
    let goesOn: Bool

    /// Nil if the event is another key.
    @MainActor
    init?(_ event: NSEvent) { nil }
}

/// Rating for photos, in the context menu and in the menu bar. No menu has it yet.
struct PhotoRatingMenu: View {
    let model: AppModel
    let count: Int?
    let photos: PhotosInMenu?
    var isInMenuBar = false

    var body: some View { EmptyView() }
}
