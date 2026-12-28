import SwiftUI
import ChidoriDomain
import ChidoriServices

/// The toolbar below the grid, as in Lightroom Classic's Library: whether the photos of
/// subfolders are shown, or in a smart collection Update, how the photos are sorted and shuffled, how many are selected, the color label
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
            if model.canShowSubfolders {
                SubfolderSwitch(model: model)
            } else {
                UpdatePhotosButton(model: model)
            }
            FolderSortMenu(model: model, showsWord: room.showsSortWord)
                .fixedSize()
            if model.folderSortOrder == .random {
                ShuffleMenu(model: model, showsName: room.showsStrategy)
                    .fixedSize()
                ReshuffleButton(model: model)
                    .labelStyle(RoomyIconLabelStyle())
                    // The keyboard focus looks the same as with the borderless style of the
                    // menus, but that one doesn't fade a button that can't be used.
                    .buttonStyle(.plain)
                    .padding(-RoomyIconLabelStyle.room)
                    .fixedSize()
            }
            HStack(spacing: 12) {
                HStack(spacing: 12) {
                    // In Loupe view, the label is for this photo alone, so it is named instead of
                    // how many are selected.
                    if model.loupe != nil, let item {
                        Text(item.displayName)
                            .font(.role(.explanation))
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .layoutPriority(1)
                            .help(item.displayName)
                        RatingMark(rating: item.rating, isShort: !room.showsLabelWord)
                    }
                    subfolderText(item, showsSymbol: room.showsSubfolderSymbol)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                // Last, because its right end always stays, and only the empty middle is before it.
                // So the subfolder stays in place when the number comes or goes.
                if model.loupe == nil, model.selection.count > 1 {
                    selectionCount(of: model.shownContents?.snapshot.count ?? model.selection.count)
                }
            }
            // Otherwise the text would look as if it belonged to the button before it.
            .padding(.leading, 12 - room.spacing)
            PhotoLabelButton(model: model, isShort: !room.showsLabelWord)
                .frame(width: room.labelWidth)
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
        .font(.role(.explanation))
        .monospacedDigit()
        .lineLimit(1)
        // Where it is matters less, so that is cut off first.
        .layoutPriority(1)
        .help(text)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(text)
        .accessibilityAddTraits(.isStaticText)
    }

    /// A text with the room that it needs once everything is selected. So when more are, it
    /// doesn't change to a shorter one, and neither does the text before it.
    private func steady(_ text: String, asWideAs widest: String) -> some View {
        Text(widest)
            .hidden()
            .overlay(alignment: .trailing) { Text(text).fixedSize() }
    }

    /// Where the active photo is, if the photos of several folders are shown.
    @ViewBuilder
    private func subfolderText(_ item: MediaItem?, showsSymbol: Bool) -> some View {
        if let item, let subfolder = model.folderToName(for: item) {
            ViewThatFits(in: .horizontal) {
                folderName(subfolder, showsSymbol: showsSymbol)
                // In a narrow window there is only room for the last folder.
                folderName(
                    subfolder.unicodeScalars.split(separator: "/").last.map(String.init) ?? subfolder,
                    showsSymbol: showsSymbol
                )
                .truncationMode(.middle)
            }
            .font(.role(.explanation))
            .lineLimit(1)
            .help(item.path.displayPath)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(item.displayName) is in \(model.shownContents?.folder == nil ? "folder" : "subfolder") \(subfolder)")
        }
    }

    @ViewBuilder
    private func folderName(_ name: String, showsSymbol: Bool) -> some View {
        if showsSymbol {
            Label(name, systemImage: "folder")
        } else {
            Text(name)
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
            let level = model.otherLoupeLevel
            wideOrShort(
                LoupeText.zoomTitle(level), short: LoupeText.short(level),
                symbol: Self.zoomSymbol(level), action: model.toggleLoupeZoom
            )
            .disabled(!model.canZoomLoupe)
        }
    }

    private static func zoomSymbol(_ level: ZoomLevel) -> String {
        switch level {
        case .fit: "arrow.down.right.and.arrow.up.left"
        // It is smaller for a photo that was enlarged, so no plus or minus.
        case .full: "1.magnifyingglass"
        // These are always larger than the whole photo.
        case .half, .double, .quadruple: "plus.magnifyingglass"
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

/// The menu for the color label below the photos. With several selected, it shows the label of the active
/// one and sets that of all. A view of its own, so that tests can make a menu of it.
struct PhotoLabelButton: View {
    let model: AppModel
    let isShort: Bool

    var body: some View {
        let item = model.selectedItem
        ColorLabelMenu(
            text: model.labelText,
            label: item?.colorLabel,
            isDisabled: !model.canLabelSelectedItem,
            accessibilityName: labelTarget(item).map { "Color label for \($0)" }
                ?? (model.selectedItemID == nil ? "Item color label, nothing selected" : "Color label, photo still loading"),
            isShort: isShort,
            onSelect: { label in
                Task.immediate { await model.chooseLabel(label, for: model.photosOfMenuItem) }
            }
        )
        .help(labelHelp(item))
    }

    private func labelTarget(_ item: MediaItem?) -> String? {
        let count = model.itemsToLabel.count
        return count > 1 ? "\(count.formatted()) photos and videos" : item?.displayName
    }

    private func labelHelp(_ item: MediaItem?) -> String {
        guard let target = labelTarget(item) else {
            return "Select a photo or video to label it"
        }
        return "Color label for \(target)" + (model.labelText.tooltip(for: item?.colorLabel).map { ": \($0)" } ?? "")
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
    /// Whether the shuffle menu has the name of the strategy, or only its symbol.
    let showsStrategy: Bool
    /// Whether the name of the active photo's subfolder has a symbol. It follows from the room
    /// and not from what else is in the middle, because the name would move when it goes.
    let showsSubfolderSymbol: Bool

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
        showsSortWord = width >= (isShuffled ? 730 : 520)
        showsStrategy = width >= 680
        // With less, the symbol would take the room of the number of selected photos.
        showsSubfolderSymbol = width >= (isShuffled ? 900 : 700)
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

#Preview("Random order, a grouping that needs no subfolders") {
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
