/// Choosing the size of the grid's thumbnails. The menu, the keys and the slider all go
/// from one number of columns to the next, because every other size would look the same.
///
/// `thumbnailSize` is what the user chose, and stays when the window is resized. What
/// the grid draws follows from it and the width, so a former width brings back its size.
extension AppModel {
    /// What the grid draws.
    var gridRow: ThumbnailGridMetrics.GridRow {
        ThumbnailGridMetrics.gridRow(width: gridWidth, requested: thumbnailSize)
    }

    var columnChoices: ClosedRange<Int> {
        ThumbnailGridMetrics.columnChoices(width: gridWidth)
    }

    /// Whether the grid is there. In every width that the window allows, there are at
    /// least two sizes.
    var canChooseThumbnailSize: Bool {
        guard gridWidth > 0, loupe == nil, let contents = shownContents, !contents.snapshot.isEmpty else {
            return false
        }
        return FolderContentsView.showsItems(of: contents)
    }

    /// Whether the thumbnails can get larger (1) or smaller (-1).
    func canStepThumbnailSize(_ step: Int) -> Bool {
        canChooseThumbnailSize && columnChoices.contains(gridRow.columns - step)
    }

    /// Makes the thumbnails larger (1), with one column fewer, or smaller (-1).
    func stepThumbnailSize(_ step: Int) {
        if canStepThumbnailSize(step) {
            chooseColumns(gridRow.columns - step)
        }
    }

    /// The same number of columns changes nothing, also not what the user chose before
    /// the window was resized.
    func chooseColumns(_ columns: Int) {
        if columns != gridRow.columns, !isLeavingFolder {
            thumbnailSize = ThumbnailGridMetrics.requestedSide(width: gridWidth, columns: columns)
        }
    }
}
