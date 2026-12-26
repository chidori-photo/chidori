import SwiftUI
import ChidoriDomain
import ChidoriServices

/// The toolbar below the grid, as in Lightroom Classic's Library: whether the photos of
/// subfolders are shown, how the photos are sorted and shuffled, how many are selected, the color label
/// of the active one, and the thumbnail size.
///
/// It is one floating piece of glass, so the menus inside it have none of their
/// own. Everything is there without a selection too, and nothing moves when that
/// changes: only the text in the middle does, and it takes the space that is left.
struct GridToolbar: View {
    let model: AppModel

    /// 1, or more with larger text.
    @ScaledMetric private var textScale: CGFloat = 1

    var body: some View {
        // Each control stays the same view at every width, so it keeps the keyboard.
        GeometryReader { space in
            bar(GridToolbarRoom(
                width: space.size.width, isShuffled: model.folderSortOrder == .random, textScale: textScale))
        }
        .frame(height: ThumbnailGridMetrics.gridToolbarHeight)
    }

    private func bar(_ room: GridToolbarRoom) -> some View {
        let item = model.selectedItem
        return HStack(spacing: room.spacing) {
            // First, because its place never changes.
            SubfolderSwitch(model: model)
            FolderSortMenu(model: model, showsWord: room.showsSortWord)
                .fixedSize()
            if model.folderSortOrder == .random {
                ShuffleMenu(model: model, nameWidth: room.presetWidth)
                ReshuffleButton(model: model)
                    .labelStyle(RoomyIconLabelStyle())
                    // The keyboard focus looks the same as with the borderless style of the
                    // menus, but that one doesn't fade a button that can't be used.
                    .buttonStyle(.plain)
                    .padding(-RoomyIconLabelStyle.room)
                    .fixedSize()
            }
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
                    selectionCount(of: model.shownContents?.snapshot.count ?? model.selection.count)
                }
                subfolderText(item)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            // Otherwise a number would look as if it belonged to the button before it.
            .padding(.leading, 12 - room.spacing)
            // With several selected, it shows the label of the active one and sets
            // that of all.
            ColorLabelMenu(
                label: item?.colorLabel,
                isDisabled: !model.canLabelSelectedItem,
                accessibilityName: labelTarget(item).map { "Color label for \($0)" }
                    ?? (model.selectedItemID == nil ? "Item color label, nothing selected" : "Color label, photo still loading"),
                isShort: !room.showsLabelWord,
                onSelect: { label in
                    Task.immediate { await model.chooseSelectedItemLabel(label) }
                }
            )
            .frame(width: room.labelWidth)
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

    /// - Parameter total: How many can be selected.
    private func selectionCount(of total: Int) -> some View {
        let count = model.selection.count
        let text = SelectionText.count(count, of: total)
        return ViewThatFits(in: .horizontal) {
            steady(text, asWideAs: SelectionText.count(total, of: total))
            // In a narrow window, only the tooltip says of how many.
            steady(SelectionText.count(count), asWideAs: SelectionText.count(total))
            // In the narrowest place there is only room for the number.
            Text(count.formatted())
                .minimumScaleFactor(0.6)
        }
        .font(.callout)
        .monospacedDigit()
        .lineLimit(1)
        // Where it is matters less, so that is cut off first.
        .layoutPriority(1)
        .help(text)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(text)
        .accessibilityAddTraits(.isStaticText)
    }

    /// A text with the room that it needs once everything is selected. So nothing beside it
    /// moves when more are, and it doesn't change to a shorter one.
    private func steady(_ text: String, asWideAs widest: String) -> some View {
        Text(widest)
            .hidden()
            .overlay(alignment: .leading) { Text(text).fixedSize() }
    }

    /// Where the active photo is, if the photos of subfolders are shown.
    @ViewBuilder
    private func subfolderText(_ item: MediaItem?) -> some View {
        if let item, let contents = model.shownContents,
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
        }
    }

    /// What the slider's place is for in Loupe view: zooming a photo, or playing a video.
    @ViewBuilder
    private func loupeButton(_ item: MediaItem?) -> some View {
        if item?.kind == .video {
            wideOrShort(
                MediaItemBrowserAction.openVideoExternally.title, short: "Open", symbol: "play.rectangle"
            ) {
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

/// Only the symbol, with some room around it that belongs to the button. Otherwise the
/// frame that shows the keyboard focus would lie on the symbol.
private struct RoomyIconLabelStyle: LabelStyle {
    /// The toolbar takes it back with a negative padding, so that nothing moves.
    static let room: CGFloat = 3

    func makeBody(configuration: Configuration) -> some View {
        configuration.icon
            .padding(Self.room)
            .contentShape(.rect)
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
/// The color label and the thumbnail size follow from the width alone, so they stay in
/// place whatever is chosen or selected. Only the word "Sort:" also depends on the order,
/// because in random order the shuffle needs its room.
struct GridToolbarRoom: Equatable {
    let spacing: CGFloat
    /// Room for the widest label, so that a longer name moves nothing.
    let labelWidth: CGFloat
    /// Whether the label is "Red label" and not only "Red".
    let showsLabelWord: Bool
    /// The slider for the thumbnail size, or what takes its place in Loupe view.
    let sizeWidth: CGFloat
    let showsSortWord: Bool
    /// The most that the shuffle menu may take, or nil if there is only room for its
    /// symbol. From the start, it is enough for the longest built-in preset.
    let presetWidth: CGFloat?

    /// The numbers leave room for how many photos are selected.
    ///
    /// - Parameter textScale: How much larger than usual the text is.
    init(width: CGFloat, isShuffled: Bool, textScale: CGFloat = 1) {
        let scale = max(textScale, 1)
        let width = width / scale
        // The narrowest grid has 419 points: in the smallest window, between the widest
        // sidebar and the right panel.
        showsLabelWord = width >= 520
        spacing = showsLabelWord ? 8 : 4
        labelWidth = (showsLabelWord ? 110 : 76) * scale
        sizeWidth = min(max(60 + (width - 420) * 0.3, 60), 160)
        showsSortWord = width >= (isShuffled ? 800 : 520)
        presetWidth = width >= 750 ? min(188 + max(width - 800, 0) * 0.5, 300) * scale : nil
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

#Preview("Random order, narrow, several selected") {
    let model = PreviewFixtures.makeShuffledModel()
    model.selectAllItems(activating: nil)
    return GridToolbar(model: model)
        .frame(width: 420)
}

#Preview("Random order without a preset") {
    let model = PreviewFixtures.makeShuffledModel()
    model.shuffleSettings = ShuffleSettings(configuration: .distributed(by: .kind))
    return GridToolbar(model: model)
        .frame(width: 900)
}

#Preview("Photos of subfolders") {
    GridToolbar(model: PreviewFixtures.makeShuffledModel())
        .frame(width: 900)
}
#endif
