import SwiftUI
import ChidoriDomain
import ChidoriServices

/// The toolbar below the grid, as in Lightroom Classic's Library: whether the photos of
/// subfolders are shown, how the photos are sorted, how many are selected, the color label
/// of the active one, and the thumbnail size.
///
/// It is one floating piece of glass, so the menus inside it have none of their
/// own. Everything is there without a selection too, and nothing moves when that
/// changes: only the text in the middle does, and it takes the space that is left.
struct GridToolbar: View {
    let model: AppModel

    /// Room for the widest label, so that a longer name moves nothing.
    @ScaledMetric private var labelWidth: CGFloat = 110
    /// 1, or more with larger text.
    @ScaledMetric private var textScale: CGFloat = 1

    var body: some View {
        // Each control stays the same view at every width, so it keeps the keyboard.
        GeometryReader { space in
            bar(GridToolbarRoom(width: space.size.width, textScale: textScale))
        }
        .frame(height: ThumbnailGridMetrics.gridToolbarHeight)
    }

    private func bar(_ room: GridToolbarRoom) -> some View {
        let item = model.selectedItem
        return HStack(spacing: 8) {
            // First, because its place never changes.
            SubfolderSwitch(model: model)
            FolderSortMenu(model: model, showsWord: room.showsSortWord)
                .fixedSize()
            HStack(spacing: 12) {
                if model.loupe != nil {
                    // Here the label is for this photo alone, so not how many are selected.
                    if let item {
                        Text(item.displayName)
                            .font(.callout)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .layoutPriority(1)
                            .help(item.displayName)
                    }
                } else if model.selection.count > 1 {
                    selectionCount
                }
                subfolderText(item)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            // With several selected, it shows the label of the active one and sets
            // that of all.
            ColorLabelMenu(
                label: item?.colorLabel,
                isDisabled: !model.canLabelSelectedItem,
                accessibilityName: labelTarget(item).map { "Color label for \($0)" }
                    ?? (model.selectedItemID == nil ? "Item color label, nothing selected" : "Color label, photo still loading"),
                onSelect: { label in
                    Task.immediate { await model.chooseSelectedItemLabel(label) }
                }
            )
            .frame(width: labelWidth)
            .help(labelTarget(item).map { "Color label for \($0)" } ?? "Select a photo or video to label it")
            Group {
                if model.loupe == nil {
                    ThumbnailSizeSlider(model: model)
                } else {
                    loupeButton(item)
                }
            }
            .frame(width: room.sizeWidth)
        }
        .menuStyle(.button)
        .buttonStyle(.borderless)
        // Borderless titles are gray, which is hard to read over some photos.
        .foregroundStyle(.primary)
        .padding(.horizontal, 12)
        .frame(height: 36)
        .gridToolbarGlass()
        .padding(.horizontal, 8)
        .frame(height: ThumbnailGridMetrics.gridToolbarHeight)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Photo toolbar")
    }

    private func labelTarget(_ item: MediaItem?) -> String? {
        let count = model.itemsToLabel.count
        return count > 1 ? "\(count.formatted()) photos and videos" : item?.displayName
    }

    private var selectionCount: some View {
        ViewThatFits(in: .horizontal) {
            Text(SelectionText.count(model.selection.count))
            // In the narrowest window there is only room for the number.
            Text(model.selection.count.formatted())
                .minimumScaleFactor(0.6)
                .accessibilityLabel(SelectionText.count(model.selection.count))
        }
        .font(.callout)
        .monospacedDigit()
        .lineLimit(1)
        // Where it is matters less, so that is cut off first.
        .layoutPriority(1)
        .help(SelectionText.count(model.selection.count))
    }

    /// Where the active photo is, if the photos of subfolders are shown.
    @ViewBuilder
    private func subfolderText(_ item: MediaItem?) -> some View {
        if let item, let contents = model.openContents,
           contents.snapshot.population.includesSubfolders,
           let subfolder = FolderSortText.subfolder(of: item, in: contents.folder) {
            ViewThatFits(in: .horizontal) {
                Label(subfolder, systemImage: "folder")
                // In a narrow window there is only room for the last folder.
                Text(subfolder.unicodeScalars.split(separator: "/").last.map(String.init) ?? subfolder)
                    .truncationMode(.middle)
            }
            .font(.callout)
            .lineLimit(1)
            .help(item.path.displayPath)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(item.displayName) is in subfolder \(subfolder)")
        } else {
            Color.clear
        }
    }

    /// What the slider's place is for in Loupe view: zooming a photo, or playing a video.
    @ViewBuilder
    private func loupeButton(_ item: MediaItem?) -> some View {
        if item?.kind == .video {
            wideOrShort("Open in External Player", short: "Open", symbol: "play.rectangle") {
                Task { await model.performMediaItemAction(.openVideoExternally) }
            }
            .disabled(!model.canPerformMediaItemAction(.openVideoExternally))
        } else {
            let isZoomed = model.isLoupeZoomed
            wideOrShort(
                isZoomed ? "Zoom to Fit" : "Zoom to 100%", short: isZoomed ? "Fit" : "100%",
                // 100% is smaller for a photo that was enlarged, so no plus or minus.
                symbol: isZoomed ? "arrow.down.right.and.arrow.up.left" : "1.magnifyingglass",
                action: model.toggleLoupeZoom
            )
            .disabled(!model.canZoomLoupe)
        }
    }

    /// A button that says less when there is no room for its whole title.
    private func wideOrShort(
        _ title: String, short: String, symbol: String, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            ViewThatFits(in: .horizontal) {
                Label(title, systemImage: symbol)
                Text(title)
                Text(short)
            }
            .lineLimit(1)
        }
        .help(title)
        .accessibilityLabel(title)
        .frame(maxWidth: .infinity, alignment: .trailing)
    }
}

extension View {
    /// macOS has no toolbar for the lower edge, so this is the one piece of glass that
    /// doesn't come with a standard component. The system's bars dim what scrolls under
    /// them; here the background color does it. Without it, white text would be hard to
    /// read over a white photo.
    func gridToolbarGlass() -> some View {
        glassEffect(.regular.tint(Color(nsColor: .windowBackgroundColor).opacity(0.5)))
    }
}

/// What the width of the grid leaves room for in its toolbar.
///
/// It follows from the width alone. So the color label and the thumbnail size stay in
/// place whatever is chosen or selected.
struct GridToolbarRoom: Equatable {
    /// The slider for the thumbnail size, or what takes its place in Loupe view.
    let sizeWidth: CGFloat
    let showsSortWord: Bool

    /// - Parameter textScale: How much larger than usual the text is.
    init(width: CGFloat, textScale: CGFloat = 1) {
        let width = width / max(textScale, 1)
        // The narrowest grid has 410 points.
        sizeWidth = min(max(60 + (width - 420) * 0.3, 60), 160)
        // With the longest order, Capture Date, 60 points are left for how many are selected.
        showsSortWord = width >= 520
    }
}

#if DEBUG
#Preview("Photo selected") {
    GridToolbar(model: PreviewFixtures.makeModel())
        .frame(width: 900)
}

#Preview("Nothing selected, narrow") {
    let model = PreviewFixtures.makeModel()
    model.selection = MediaSelection()
    return GridToolbar(model: model)
        .frame(width: 420)
}

#Preview("Several selected") {
    let model = PreviewFixtures.makeModel()
    model.selectAllItems(activating: nil)
    return GridToolbar(model: model)
        .frame(width: 900)
}

#Preview("Loupe view") {
    let model = PreviewFixtures.makeModel()
    model.loupe = LoupeState()
    return GridToolbar(model: model)
        .frame(width: 900)
}

#Preview("Photos of subfolders") {
    GridToolbar(model: PreviewFixtures.makeShuffledModel())
        .frame(width: 900)
}
#endif
