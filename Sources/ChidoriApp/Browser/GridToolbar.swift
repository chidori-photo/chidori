import SwiftUI
import ChidoriDomain
import ChidoriServices

/// The toolbar below the grid, as in Lightroom Classic's Library: whether the photos of
/// subfolders are shown, or in a smart collection Update, how the photos are sorted and shuffled, how many are selected, the rating
/// and the color label of the active one, and the thumbnail size.
///
/// It has no background of its own: `PhotosAboveToolbar` makes it a bar of macOS's, so the menus
/// inside it have no glass either. Everything is there without a selection too, and nothing moves when that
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
            FolderSortMenu(model: model, title: room.sortTitle)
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
            Group {
                if model.loupe != nil, model.selection.count > 1 {
                    // A rating, a label or a keyword goes to all of them there too, and most can be out of
                    // sight. So the number comes first, and the name goes before the number is all that is left.
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: room.textGap) {
                            place(of: item, room).frame(idealWidth: 60)
                            selectionCount(showsTotal: true)
                        }
                        HStack(spacing: room.textGap) {
                            place(of: item, room).frame(idealWidth: 60)
                            selectionCount(showsTotal: false)
                        }
                        selectionCount(showsTotal: false)
                        shortSelectionCount
                    }
                    .frame(maxWidth: .infinity, alignment: .trailing)
                } else {
                    HStack(spacing: room.textGap) {
                        place(of: item, room)
                        // Last, because its right end always stays, and only the empty middle is before it.
                        // So the subfolder stays in place when the number comes or goes.
                        if model.selection.count > 1 {
                            ViewThatFits(in: .horizontal) {
                                selectionCount(showsTotal: true)
                                // In a narrow window, only the tooltip says of how many.
                                selectionCount(showsTotal: false)
                                // In the narrowest place there is only room for the number.
                                shortSelectionCount
                            }
                            // Where it is matters less, so that is cut off first.
                            .layoutPriority(1)
                        }
                    }
                }
            }
            // Otherwise the texts would look as if they belonged to the controls beside them.
            .padding(.horizontal, room.textGap - room.spacing)
            // In the order of the line below a photo.
            PhotoRatingButton(model: model, isShort: !room.showsStars)
                .frame(width: room.ratingWidth)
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
        .padding(.horizontal, 20)
        .frame(height: ThumbnailGridMetrics.gridToolbarHeight)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Photo toolbar")
    }

    /// The active photo's name in Loupe view, and where it is.
    private func place(of item: MediaItem?, _ room: GridToolbarRoom) -> some View {
        HStack(spacing: 12) {
            if model.loupe != nil, let item {
                Text(item.displayName)
                    .font(.role(.explanation))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .layoutPriority(1)
                    .help(item.displayName)
            }
            subfolderText(item, showsSymbol: room.showsSubfolderSymbol)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// How many are selected, with the room that it needs once all are. So when more are, it doesn't change
    /// to a shorter text, and neither does the text before it.
    private func selectionCount(showsTotal: Bool) -> some View {
        let (count, total) = (model.selection.count, selectableCount)
        func text(_ count: Int) -> String {
            showsTotal ? SelectionText.count(count, of: total) : SelectionText.count(count)
        }
        return selectionText(Text(text(total)).hidden().overlay(alignment: .trailing) { Text(text(count)).fixedSize() })
    }

    private var shortSelectionCount: some View {
        selectionText(Text(model.selection.count.formatted()).minimumScaleFactor(0.6))
    }

    /// How many can be selected.
    private var selectableCount: Int { model.shownContents?.snapshot.count ?? model.selection.count }

    private func selectionText(_ text: some View) -> some View {
        let whole = SelectionText.count(model.selection.count, of: selectableCount)
        return text
            .font(.role(.explanation))
            .monospacedDigit()
            .lineLimit(1)
            .help(whole)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(whole)
            .accessibilityAddTraits(.isStaticText)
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
                .frame(idealWidth: 30)
                // With less, a sliver of it would be left.
                Color.clear.frame(width: 0, height: 0)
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
            accessibilityName: model.nameOfPhotosToLabel.map { "Color label for \($0)" }
                ?? (model.selectedItemID == nil ? "Item color label, nothing selected" : "Color label, photo still loading"),
            isShort: isShort,
            onSelect: { label in
                Task.immediate { await model.chooseLabel(label, for: model.photosOfMenuItem) }
                model.panels?.menuOfPhotosWasUsed()
            }
        )
        .help(labelHelp(item))
    }

    private func labelHelp(_ item: MediaItem?) -> String {
        guard let target = model.nameOfPhotosToLabel else {
            return "Select a photo or video to label it"
        }
        return "Color label for \(target)" + (model.labelText.tooltip(for: item?.colorLabel).map { ": \($0)" } ?? "")
    }
}

extension AppModel {
    /// What the menus for the color label and the rating below the photos are for. Nil if nothing is
    /// selected or the photo is still loading.
    var nameOfPhotosToLabel: String? {
        let count = selection.count
        return count > 1 ? "\(count.formatted()) photos and videos" : selectedItem?.displayName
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

/// What the width of the grid leaves room for in its toolbar.
///
/// The rating, the color label and the thumbnail size follow from the width alone, so they stay in
/// place whatever is chosen or selected. Only the title of the sort menu also depends on the order,
/// because in random order the shuffle needs its room.
struct GridToolbarRoom: Equatable {
    let spacing: CGFloat
    /// Room for five stars or "No rating".
    let ratingWidth: CGFloat
    /// Whether the rating is "★★★" and not only "★3".
    let showsStars: Bool
    /// Room for the widest label, so that a longer name moves nothing.
    let labelWidth: CGFloat
    /// Whether the label is "Red label" and not only "Red".
    let showsLabelWord: Bool
    /// The slider for the thumbnail size, or what takes its place in Loupe view.
    let sizeWidth: CGFloat
    let sortTitle: FolderSortMenu.Title
    /// The space around the texts in the middle and between them.
    let textGap: CGFloat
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
        showsLabelWord = width >= 600
        spacing = showsLabelWord ? 8 : 4
        labelWidth = (showsLabelWord ? 110 : 76) * scale
        showsStars = width >= 850
        ratingWidth = (showsStars ? 96 : 44) * scale
        sizeWidth = min(max(60 + (width - 420) * 0.3, 60), 160)
        sortTitle = if isShuffled {
            width >= 790 ? .full : width >= 490 ? .withoutWord : .onlySymbol
        } else {
            width >= 600 ? .full : width >= 450 ? .withoutWord : .onlyName
        }
        // Beside "Date Modified" in the narrowest place, a number such as 12,345 needs every point.
        textGap = sortTitle == .onlyName ? 6 : 12
        showsStrategy = width >= 750
        // With less, the symbol would take the room of the number of selected photos.
        showsSubfolderSymbol = width >= (isShuffled ? 1_010 : 780)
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

#Preview("Loupe view, several selected, narrow") {
    let model = PreviewFixtures.makeModel()
    model.selectAllItems(activating: nil)
    model.loupe = LoupeState()
    return GridToolbar(model: model)
        .frame(width: 420)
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
