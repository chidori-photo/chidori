import AppKit
import SwiftUI
import ChidoriDomain
import ChidoriServices

/// Loupe view isn't built yet. This is only what its tests need to compile.
struct LoupeState: Equatable {
    var isZoomed = false
}

extension AppModel {
    var selectionAnnouncement: String? { nil }

    func openLoupe() {}
    func closeLoupe() {}
}

struct LoupeView: View {
    let model: AppModel
    let contents: OpenFolderContents

    var body: some View { EmptyView() }
}

final class LoupePhotoView: NSView {
    var image: CGImage? { nil }
}

enum LoupeText {
    static func message(for error: LargePhotoError) -> String? { nil }
}

enum LoupeLayout {
    static func fullSize(of item: MediaItem) -> PixelSize? { nil }

    static func size(
        full: PixelSize, loaded: PixelSize?, area: CGSize, scale: CGFloat, isZoomed: Bool
    ) -> CGSize {
        .zero
    }
}
