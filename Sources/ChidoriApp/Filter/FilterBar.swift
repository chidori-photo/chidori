import SwiftUI
import ChidoriDomain
import ChidoriServices

/// The row over the grid, or above the large photo, that says what is filtered.
///
/// With the bar shown, it has the controls. With the bar hidden, the row is there only
/// while a filter hides photos, and says so in words. Both have the same height, and the
/// number of photos and the button that clears the filter stay in the same place.
///
/// `LibraryMessages` shows it below the messages, with the same matte background.
struct FilterBar: View {
    /// With the line below it. One point more, and the smallest window would have no room
    /// for the filmstrip.
    static let height: CGFloat = 32

    let model: AppModel

    /// How much fits into the row.
    private enum Room {
        /// Letters for the labels, and the number of photos in two lines.
        case little
        /// Letters for the labels.
        case some
        /// The names of the labels.
        case plenty

        init(width: CGFloat) {
            self = width < 650 ? .little : width < 940 ? .some : .plenty
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            // Each control stays the same view at every width, so it keeps the keyboard, and
            // the list of keywords stays open.
            GeometryReader { space in
                row(Room(width: space.size.width), width: space.size.width)
                    .frame(width: space.size.width, height: space.size.height)
            }
            Divider()
        }
        .frame(height: Self.height)
        .controlSize(.small)
        .font(.role(.explanation))
        .task {
            await model.loadFilterKeywords()
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Filter")
    }

    private func row(_ room: Room, width: CGFloat) -> some View {
        HStack(spacing: 8) {
            Group {
                if model.filtering.showsBar {
                    controls(room, width: width)
                } else {
                    summary
                }
            }
            // The rest has a fixed size, so this gets what is left.
            .frame(maxWidth: .infinity, alignment: .leading)
            count(room)
                .fixedSize()
            // Also without a filter, when it is gray, so that nothing moves with the first one.
            UpdateCollectionButton(model: model)
            clearButton(room)
                .fixedSize()
        }
        // Not before the progress is there, or it would flicker if a folder is ready at once.
        .disabled(model.shownContents == nil)
        .padding(.horizontal, 12)
    }

    // MARK: - What is filtered

    private var chosen: MediaFilter { model.filtering.chosen }

    private var summary: some View {
        let text = FilterText.summary(model.namedFilter, in: model.filtering.keywords, labels: model.labelText)
        return Label {
            Text(text.isEmpty ? "" : "Filter: \(text)")
                .lineLimit(1)
                .truncationMode(.tail)
        } icon: {
            Image(systemName: "line.3.horizontal.decrease.circle.fill")
                .accessibilityHidden(true)
        }
        .help(text)
    }

    private func controls(_ room: Room, width: CGFloat) -> some View {
        HStack(spacing: 8) {
            // First, because only a new name in Settings changes their width. So each keeps its place.
            labels(room, width: width)
                .fixedSize()
            FilterRatingMenu(model: model, isShort: room == .little)
            Button {
                model.filtering.isChoosingKeywords.toggle()
            } label: {
                if room == .little {
                    Image(systemName: "tag")
                } else {
                    Label("Keywords", systemImage: "tag")
                }
            }
            .fixedSize()
            .help("Choose keywords (⌘F)")
            .accessibilityLabel("Keywords")
            .accessibilityHint("Opens a list for choosing the keywords that a photo needs.")
            .popover(isPresented: Binding(
                get: { model.filtering.isChoosingKeywords },
                set: { model.filtering.isChoosingKeywords = $0 }
            ), arrowEdge: .bottom) {
                FilterKeywordList(model: model)
            }
            keywords
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// The chosen keywords, or only their number where there is no room for them.
    @ViewBuilder
    private var keywords: some View {
        let chosen = FilterText.keywords(chosen, in: model.filtering.keywords)
        if !chosen.isEmpty {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 6) {
                    ForEach(chosen, id: \.id) { keyword in
                        FilterKeywordButton(model: model, id: keyword.id, name: keyword.name)
                    }
                }
                keywordCount(chosen, isShort: false)
                // In the narrowest row, after the button with the tag.
                keywordCount(chosen, isShort: true)
            }
            .modifier(KeywordReading(model: model, isForPanel: false))
        }
    }

    private func keywordCount(_ chosen: [(id: Int64, name: String)], isShort: Bool) -> some View {
        let text = chosen.count == 1 ? "1 keyword" : "\(chosen.count) keywords"
        return Button(isShort ? "\(chosen.count)" : text) {
            model.filtering.isChoosingKeywords = true
        }
        .fixedSize()
        .help(chosen.map(\.name).joined(separator: ", "))
        .accessibilityLabel(text)
        .accessibilityHint("Opens the list, where each can be removed.")
    }

    /// How wide the name of a label may be. It follows from the width alone, as everything here. In
    /// the narrowest row with names, the longest color just fits, and a wider one gives the five
    /// names half of what it has more.
    static func nameWidth(in width: CGFloat) -> CGFloat {
        min(44 + max(width - 940, 0) / 10, 160)
    }

    private func labels(_ room: Room, width: CGFloat) -> some View {
        HStack(spacing: 2) {
            ForEach(ColorLabelText.choices, id: \.self) { label in
                FilterLabelButton(
                    text: model.labelText, label: label, nameWidth: room == .plenty ? Self.nameWidth(in: width) : nil,
                    isChosen: chosen.labels.contains(label)
                ) {
                    model.toggleFilterLabel(label)
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Color labels")
    }

    // MARK: - What it finds

    @ViewBuilder
    private func count(_ room: Room) -> some View {
        if let contents = model.shownContents {
            let total = contents.allItems.count
            let found = contents.snapshot.count
            Group {
                if model.isLookingForPhotos {
                    Text(room == .little ? "Looking…" : FilterText.looking)
                } else if contents.filter.isEmpty {
                    Text(FilterText.photos(total))
                } else if room == .little {
                    VStack(alignment: .trailing, spacing: -1) {
                        Text(found.formatted())
                        Text("of \(total.formatted())")
                    }
                    .font(.role(.smallest))
                } else {
                    Text(FilterText.found(found, of: total))
                }
            }
            .monospacedDigit()
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(
                model.isLookingForPhotos ? FilterText.looking
                    : contents.filter.isEmpty ? FilterText.photos(total)
                    : FilterText.found(found, of: total)
            )
            .accessibilityAddTraits(.isStaticText)
        }
    }

    private func clearButton(_ room: Room) -> some View {
        Button {
            model.clearFilter()
        } label: {
            if room == .little {
                Image(systemName: "xmark")
            } else {
                Text(FilterText.clear)
            }
        }
        .disabled(chosen.isEmpty)
        .help("Show all photos again")
        .accessibilityLabel(FilterText.clear)
    }
}

/// A chosen keyword. Pressing it removes it from the filter.
struct FilterKeywordButton: View {
    let model: AppModel
    let id: Int64
    let name: String

    var body: some View {
        Button {
            model.toggleFilterKeyword(id)
        } label: {
            HStack(spacing: 4) {
                Text(name)
                    .lineLimit(1)
                Image(systemName: "xmark")
                    .imageScale(.small)
            }
        }
        .help("Remove \(name) from the filter")
        .accessibilityLabel("Remove \(name) from the filter")
        .keywordContextMenu(model: model, keywordID: id)
    }
}

/// Chooses a color label, or "no label". A letter and the place in the row tell the labels
/// apart without color, and a frame which ones are chosen.
///
/// The letter is that of the color, also for a label with a name of the user's own: several of
/// those can begin with the same letter, or with none. The tooltip has both.
private struct FilterLabelButton: View {
    let text: ColorLabelText
    let label: ChidoriDomain.Label?
    /// The most that the name may take, or nil if there is no room for names.
    let nameWidth: CGFloat?
    let isChosen: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                mark
                if let nameWidth {
                    // "No label" always has its room.
                    AtMost(width: label == nil ? .infinity : nameWidth) {
                        Text(text.shortText(for: label))
                            .lineLimit(1)
                    }
                }
            }
            .padding(.horizontal, nameWidth == nil ? 3 : 5)
            .frame(height: 22)
            .chosenFrame(isChosen)
        }
        .buttonStyle(.plain)
        .help("Show photos with \(text.labelTextInSentence(for: label))")
        .accessibilityLabel(text.labelText(for: label))
        .accessibilityAddTraits(isChosen ? .isSelected : [])
    }

    @ViewBuilder
    private var mark: some View {
        if let label {
            Text(ColorLabelText.color(of: label).prefix(1))
                .font(.system(size: 10, weight: .bold))
                // Black can be read on all five colors, in light and dark appearance.
                .foregroundStyle(.black)
                .frame(width: 16, height: 16)
                .background(label.displayColor, in: Circle())
        } else {
            Image(systemName: "circle.slash")
                .font(.system(size: 14))
                .frame(width: 16, height: 16)
        }
    }
}

/// Stands in place of the photos if the filter hides them all. A message above says if
/// photos may be lacking.
struct NothingFoundView: View {
    let model: AppModel

    var body: some View {
        VStack(spacing: 12) {
            Text(FilterText.nothingFound)
            Button(FilterText.clear) {
                model.clearFilter()
            }
            .accessibilityHint("Shows all photos of the folder again.")
        }
        .font(.role(.explanation))
        .multilineTextAlignment(.center)
        .frame(maxWidth: 420)
        .padding(16)
    }
}

extension View {
    /// VoiceOver says how many photos another filter shows. A refresh isn't news.
    func announcesFilter(model: AppModel) -> some View {
        onChange(of: AnnouncedFilter(model.openContents)) { old, new in
            if old.source == new.source, let contents = model.openContents {
                Announcement.post(FilterText.announcement(contents))
            }
        }
        .onNews(of: model.filtering.failed, in: model) { _, failed in
            if failed != nil, let text = model.filterFailureText {
                Announcement.post(MessageKind.problem.spoken(text))
            }
        }
    }
}

/// `onChange` compares one value, so this puts both into one.
private struct AnnouncedFilter: Equatable {
    let source: PhotoSource?
    let filter: MediaFilter?

    init(_ contents: OpenFolderContents?) {
        source = contents?.source
        filter = contents?.filter
    }
}

#if DEBUG
#Preview("Bar") {
    let model = PreviewFixtures.makeModel()
    model.filtering.showsBar = true
    model.toggleFilterLabel(.red)
    model.toggleFilterLabel(nil)
    return FilterBar(model: model)
        .frame(width: 1_180)
}

#Preview("Narrow") {
    let model = PreviewFixtures.makeModel()
    model.filtering.showsBar = true
    model.toggleFilterKeyword(1)
    model.toggleFilterLabel(.blue)
    return FilterBar(model: model)
        .frame(width: 420)
}

#Preview("Bar hidden") {
    let model = PreviewFixtures.makeModel()
    model.toggleFilterKeyword(1)
    model.toggleFilterLabel(.blue)
    return FilterBar(model: model)
        .frame(width: 700)
}

#Preview("Nothing found") {
    NothingFoundView(model: PreviewFixtures.makeModel())
        .frame(width: 600, height: 300)
}
#endif
