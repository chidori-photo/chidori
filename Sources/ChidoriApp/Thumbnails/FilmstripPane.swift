import AppKit
import SwiftUI

/// The filmstrip with its upper edge, which the user drags to make it taller or shorter.
///
/// A view of its own, so that SwiftUI updates nothing else at each step of a drag.
struct FilmstripPane: View {
    let model: AppModel
    let contents: OpenFolderContents
    /// The largest thumbnails that have room.
    let largestSide: Double
    let scrollerStyle: NSScroller.Style

    /// How far the edge reaches above the hairline, and below it as far as the inset. Both are
    /// empty space, between the controls of the grid's toolbar and the photos of the strip.
    private static let aboveEdge: CGFloat = 3

    /// With the line above it.
    static func height(side: Double, scrollerStyle: NSScroller.Style) -> Double {
        ThumbnailGridMetrics.filmstripHeight(side: side, scrollerStyle: scrollerStyle) + 1
    }

    var body: some View {
        let side = model.filmstripSize.drawn(upTo: largestSide)
        VStack(spacing: 0) {
            Divider()
            ThumbnailGridView(
                model: model,
                source: contents.source,
                snapshot: contents.snapshot,
                snapshotRevision: model.folderSnapshotRevision,
                loadedItems: contents.loadedItems,
                unavailableItemIDs: model.unavailableItemIDs,
                accessibilityLabel: "Filmstrip",
                selection: model.selection,
                layout: .filmstrip,
                thumbnailSize: side,
                scrollRestore: model.filmstripScrollRestore
            )
            .frame(height: ThumbnailGridMetrics.filmstripHeight(side: side, scrollerStyle: scrollerStyle))
        }
        .overlay(alignment: .top) {
            PaneEdge(height: model.filmstripSize, label: "Filmstrip size")
                .frame(height: Self.aboveEdge + 1 + ThumbnailGridMetrics.filmstripInset)
                .offset(y: -Self.aboveEdge)
        }
        .onChange(of: largestSide, initial: true) {
            model.filmstripSize.largest = largestSide
        }
        .onDisappear {
            model.filmstripSize.largest = nil
        }
    }
}

#if DEBUG
#Preview("Filmstrip with its edge") {
    let model = PreviewFixtures.makeModel()
    return Group {
        if let contents = model.openContents {
            FilmstripPane(
                model: model, contents: contents,
                largestSide: ThumbnailGridMetrics.maximumFilmstripSide, scrollerStyle: .overlay)
        }
    }
    .padding(.top, 200)
    .frame(width: 760)
}
#endif
