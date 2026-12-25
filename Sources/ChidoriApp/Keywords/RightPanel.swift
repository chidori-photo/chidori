import SwiftUI

/// The panel on the right, with collapsible sections as in Lightroom Classic. It is the
/// same next to the grid and next to Loupe view.
struct RightPanel: View {
    static let width: CGFloat = 240

    fileprivate static let fieldID = "keywordField"

    let model: AppModel

    var body: some View {
        // `@Bindable` makes bindings to the properties of an observable object.
        @Bindable var model = model
        // This reads nothing that changes with each selected photo or typed letter. SwiftUI
        // would go through all rows of the list again, and there can be thousands.
        return ScrollViewReader { scrolling in
            List {
                Section(isExpanded: $model.expandsKeywording) {
                    Group {
                        KeywordField(model: model)
                            .id(Self.fieldID)
                        KeywordingRows(model: model)
                        ChosenKeywordRow(model: model)
                            .lineLimit(nil)
                    }
                    .panelText()
                } header: {
                    heading("Keywording")
                }
                Section(isExpanded: $model.expandsRecentKeywords) {
                    RecentKeywordRows(model: model)
                        .lineLimit(nil)
                        .panelText()
                } header: {
                    heading("Recent Keywords")
                }
                Section(isExpanded: $model.expandsKeywordList) {
                    KeywordListSection(model: model)
                        .panelText()
                } header: {
                    heading("Keyword List")
                }
            }
            .modifier(PanelScrolling(model: model, scrolling: scrolling))
        }
        // Gives the sections a triangle to collapse them.
        .listStyle(.sidebar)
        // Rows as high as those of the folder tree, with the usual size of text.
        .environment(\.sidebarRowSize, .small)
        .accessibilityLabel("Keywords")
        .modifier(KeywordReading(model: model))
    }

    /// macOS draws the headings in a sidebar's list so pale that they are hard to read, with a
    /// contrast of 1.9 to 1 in light mode. Their weight and their place set them off as well.
    private func heading(_ title: String) -> some View {
        Text(title)
            .foregroundStyle(Color.primary)
            // To the left edge of the rows, which the list puts a little further to the right.
            .padding(.leading, 2)
            .background(SectionsWithoutSlide())
    }
}

/// Opens and closes the section of a heading at once, as everything else in the panel appears.
///
/// SwiftUI's list is an `NSOutlineView` underneath. When the user presses a triangle, that slides
/// the rows for a quarter of a second, also with Reduce Motion, and SwiftUI has no setting for it.
private struct SectionsWithoutSlide: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { HeadingView() }
    func updateNSView(_ view: NSView, context: Context) {}

    /// An empty view behind the heading. It knows the list, because it is in it.
    private final class HeadingView: NSView {
        override init(frame: NSRect) {
            super.init(frame: frame)
            // AppKit tells about it right before it slides the rows, in the group of animations
            // that they belong to. It forgets the observer when this view is gone.
            for name in [NSOutlineView.itemWillExpandNotification, NSOutlineView.itemWillCollapseNotification] {
                NotificationCenter.default.addObserver(self, selector: #selector(sectionWillChange), name: name, object: nil)
            }
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("not from a storyboard") }

        @objc private func sectionWillChange(_ notification: Notification) {
            // The folder tree says the same about its folders.
            if let list = notification.object as? NSOutlineView, isDescendant(of: list) {
                NSAnimationContext.current.duration = 0
            }
        }
    }
}

private extension View {
    /// The size and color of the text in the rows, unless one of them has its own. Without a
    /// color, macOS draws it gray in a sidebar's list while another window is in front.
    func panelText() -> some View {
        font(.body).foregroundStyle(Color.primary)
    }
}

/// Reads the keywords of the selection.
///
/// A modifier is a view around another one. What only its own `body` reads doesn't update
/// that one.
private struct KeywordReading: ViewModifier {
    let model: AppModel

    /// What the keywords are read again for.
    private struct Request: Equatable {
        let itemIDs: Set<Int64>
        /// A check of the folder can have moved keywords to one of its photos.
        let revision: Int
        /// The user changed some.
        let keywordRevision: Int
        let retries: Int
    }

    func body(content: Content) -> some View {
        let request = Request(
            itemIDs: model.itemsForKeywords,
            revision: model.folderSnapshotRevision,
            keywordRevision: model.keywordRevision,
            retries: model.keywordRetries
        )
        // Another request cancels the one before.
        content.task(id: request) {
            await model.readKeywords(of: request.itemIDs)
        }
    }
}

/// Scrolls to what the keyboard is about.
private struct PanelScrolling: ViewModifier {
    let model: AppModel
    let scrolling: ScrollViewProxy

    func body(content: Content) -> some View {
        let list = model.keywordList
        content
            .onChange(of: model.keywordFieldRequest) {
                scrolling.scrollTo(RightPanel.fieldID)
            }
            .onChange(of: list.fieldRequest) {
                scrolling.scrollTo(KeywordListSection.fieldID)
            }
            .onChange(of: list.text) {
                // The arrow keys can have gone far down from it.
                scrolling.scrollTo(KeywordListSection.fieldID)
            }
            .onChange(of: list.renamedID) { _, id in
                if let row = list.rows.first(where: { $0.keywordID == id }) {
                    scrolling.scrollTo(row.id)
                }
            }
            .onChange(of: list.highlighted) {
                if let row = list.highlightedRow {
                    scrolling.scrollTo(row.id)
                }
            }
    }
}

/// The keywords of the selection, or why there are none.
private struct KeywordingRows: View {
    let model: AppModel

    var body: some View {
        // A sidebar's list would cut everything off after one line.
        Group { rows }.lineLimit(nil)
    }

    @ViewBuilder
    private var rows: some View {
        let total = model.itemsForKeywords.count
        if total == 0 {
            Text(KeywordText.nothingSelected)
        } else if total > AppModel.labelLimit {
            Text(KeywordText.tooMany)
        } else if let keywords = model.shownKeywords {
            if let entries = keywords.entries {
                rows(entries, total: total)
            } else {
                Text(KeywordText.notRead)
                Button("Try Again") {
                    model.keywordRetries += 1
                }
                .accessibilityLabel("Try Again to Read the Keywords")
            }
        }
    }

    private func rows(_ entries: [SelectionKeywords.Entry], total: Int) -> some View {
        // One row of the list, whose rows would be twice as far apart.
        VStack(alignment: .leading, spacing: 0) {
            if total > 1 {
                Text(KeywordText.keywords(of: total))
                    .font(.callout)
                    .monospacedDigit()
                    .padding(.bottom, 3)
            }
            if entries.isEmpty {
                Text(KeywordText.noKeywords)
            }
            ForEach(entries) { entry in
                let isHighlighted = entry.id == model.highlightedKeyword?.id
                HStack(alignment: .firstTextBaseline, spacing: 2) {
                    HStack(alignment: .firstTextBaseline) {
                        path(entry.names)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        if let share = KeywordText.share(entry.count, of: total) {
                            Text(share)
                                .font(.callout)
                                .monospacedDigit()
                                // The path makes room, never the number.
                                .fixedSize()
                        }
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(KeywordText.spoken(entry, of: total))
                    .accessibilityAddTraits(isHighlighted ? .isSelected : [])
                    if entry.count < total {
                        button("plus.circle", KeywordText.complete(entry, total), key: "Return") {
                            model.changeSelectedKeyword(.add([.existing(entry.id)]))
                        }
                    }
                    button("minus.circle", KeywordText.remove(entry), key: "Delete") {
                        model.changeSelectedKeyword(.remove(entry.id))
                    }
                }
                .keywordRow(isHighlighted: isHighlighted)
            }
        }
    }

    /// The name of a keyword after those it is in, as in `Italy > Rome`. Its own name is bold,
    /// as nowhere else in the panel: these are the keywords that the photos have.
    private func path(_ names: [String]) -> Text {
        let parents = names.dropLast().map { "\($0) > " }.joined()
        return Text("\(Text(verbatim: KeywordPlaceText.keepingSigns(parents)))\(Text(verbatim: names.last ?? "").fontWeight(.semibold))")
    }

    /// - Parameter key: What does the same in the empty field, once the arrow keys chose
    ///   the keyword.
    private func button(
        _ symbol: String, _ name: String, key: String, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .frame(minWidth: 20, minHeight: 20)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(!model.canChangePhotos)
        .help("\(name) (\(key))")
        .accessibilityLabel(name)
    }
}

#if DEBUG
#Preview("One photo") {
    RightPanel(model: PreviewFixtures.makeModel())
        .frame(width: 240, height: 400)
}

#Preview("Several photos") {
    let model = PreviewFixtures.makeModel()
    model.selectAllItems(activating: nil)
    return RightPanel(model: model)
        .frame(width: 240, height: 400)
}

#Preview("Nothing selected") {
    let model = PreviewFixtures.makeModel()
    model.selectItem(nil)
    return RightPanel(model: model)
        .frame(width: 240, height: 400)
}
#endif
