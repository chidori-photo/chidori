import SwiftUI

/// The panel on the right, with collapsible sections as in Lightroom Classic. It is the
/// same next to the grid and next to Loupe view.
///
/// The Keyword List scrolls by itself, and the sections above it together. How high both are depends only
/// on which are open. Otherwise a keyword more on the photos would move the rows of the list, and a second
/// click at the same place would be on another keyword.
struct RightPanel: View {
    static let width: CGFloat = 240

    fileprivate static let fieldID = "keywordField"

    let model: AppModel

    var body: some View {
        // `@Bindable` makes bindings to the properties of an observable object.
        @Bindable var model = model
        // This reads nothing that changes with each selected photo or typed letter. SwiftUI
        // would go through all rows of the lists again, and there can be thousands.
        return SectionLayout(sections: [
            ShownSection(share: .keywording, isOpen: model.expandsKeywording || model.expandsRecentKeywords),
            ShownSection(share: .keywordList, isOpen: model.expandsKeywordList),
        ]) {
            ScrollViewReader { scrolling in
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
                }
                .modifier(KeywordingScrolling(model: model, scrolling: scrolling))
                .panelList()
            }
            .accessibilityLabel("Keywords")
            // A list of its own, so that no row above it moves one that the user is about to click.
            KeywordListScroller(sideways: model.keywordList.sideways, isOpen: model.expandsKeywordList) {
                ScrollViewReader { scrolling in
                    List {
                        Section(isExpanded: $model.expandsKeywordList) {
                            KeywordListSection(model: model)
                                .panelText()
                        } header: {
                            heading("Keyword List")
                        }
                    }
                    .modifier(KeywordListScrolling(model: model, scrolling: scrolling))
                    .panelList()
                }
                .accessibilityLabel("Keyword List")
            }
            // The sections above it scroll under this line.
            .overlay(alignment: .top) { Divider() }
        }
        .modifier(KeywordReading(model: model))
    }

    /// macOS draws the headings in a sidebar's list so pale that they are hard to read, with a
    /// contrast of 1.9 to 1 in light mode. Their weight and their place set them off as well.
    private func heading(_ title: String) -> some View {
        Text(title)
            .foregroundStyle(Color.primary)
            // To the left edge of the rows, which the list puts a little further to the right.
            .padding(.leading, 2)
    }
}

extension SectionShare {
    /// Keywording and Recent Keywords, which scroll together.
    static let keywording = SectionShare(
        name: "Keywording", closedHeight: 2 * closedHeight, leastHeight: 2 * closedHeight)
    static let keywordList = SectionShare(
        name: "Keyword List", key: "keywordListHeight", closedHeight: closedHeight, leastHeight: closedHeight)

    /// The room for the heading of a closed section, with the space around it.
    private static let closedHeight = 30.0
}

private extension View {
    /// How both lists look.
    func panelList() -> some View {
        // Gives the sections a triangle to collapse them.
        listStyle(.sidebar)
            // Rows as high as those of the folder tree, with the usual size of text.
            .environment(\.sidebarRowSize, .small)
    }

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
struct KeywordReading: ViewModifier {
    let model: AppModel
    /// Whether it is for the panel. The filter bar needs them too, for the menus of its
    /// keywords, but only while there is no panel that reads them.
    var isForPanel = true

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
        let request = isForPanel || !model.showsRightPanel ? Request(
            itemIDs: model.itemsForKeywords,
            revision: model.folderSnapshotRevision,
            keywordRevision: model.keywordRevision,
            retries: model.keywordRetries
        ) : nil
        // Another request cancels the one before.
        content.task(id: request) {
            if let request {
                await model.readKeywords(of: request.itemIDs)
            }
        }
    }
}

/// Scrolls to what the keyboard is about in Keywording. `ScrollsIntoView` does it for what the
/// field offers and asks, which isn't a row of the list.
private struct KeywordingScrolling: ViewModifier {
    let model: AppModel
    let scrolling: ScrollViewProxy

    func body(content: Content) -> some View {
        content
            .onChange(of: model.keywordFieldRequest) {
                scrolling.scrollTo(RightPanel.fieldID)
            }
            .onChange(of: model.highlightedKeyword?.id) { _, id in
                if let id {
                    scrolling.scrollTo(id)
                }
            }
    }
}

/// The same in the Keyword List.
private struct KeywordListScrolling: ViewModifier {
    let model: AppModel
    let scrolling: ScrollViewProxy

    func body(content: Content) -> some View {
        let list = model.keywordList
        content
            .onChange(of: list.fieldRequest) {
                scrolling.scrollTo(KeywordListSection.fieldID)
            }
            .onChange(of: list.text) {
                // The arrow keys can have gone far down from it.
                scrolling.scrollTo(KeywordListSection.fieldID)
            }
            .onChange(of: list.renamedID, initial: true) { _, id in
                if let row = list.rows.first(where: { $0.keywordID == id }) {
                    scrolling.scrollTo(row.id)
                    list.sideways.showName(ofDepth: row.depth)
                }
            }
            .onChange(of: list.highlightRequest) {
                if let row = list.highlightedRow {
                    scrolling.scrollTo(row.id)
                    list.sideways.showName(ofDepth: row.depth)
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
                rows(entries, of: keywords)
            } else {
                Text(KeywordText.notRead)
                Button("Try Again") {
                    model.keywordRetries += 1
                }
                .accessibilityLabel("Try Again to Read the Keywords")
            }
        }
    }

    private func rows(_ entries: [SelectionKeywords.Entry], of shown: SelectionKeywords) -> some View {
        let total = shown.total
        return Group {
            if shown.itemIDs.count > 1 {
                Text(KeywordText.keywords(of: shown))
                    .font(.role(.explanation))
                    .monospacedDigit()
            }
            if entries.isEmpty {
                Text(KeywordText.noKeywords)
            }
            ForEach(entries) { entry in
                row(entry, total, of: shown)
            }
        }
    }

    private func row(_ entry: SelectionKeywords.Entry, _ total: Int, of shown: SelectionKeywords) -> some View {
        let isHighlighted = entry.id == model.highlightedKeyword?.id
        // A number has room beside the path. Words go below it.
        let layout = entry.count == 0
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline))
        return HStack(alignment: .firstTextBaseline, spacing: 2) {
            layout {
                path(entry.names)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if let share = KeywordText.share(entry.count, of: total) {
                    Text(share)
                        .font(.role(.explanation))
                        .monospacedDigit()
                        // The path makes room, never the number.
                        .fixedSize()
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(KeywordText.spoken(entry, in: shown))
            .accessibilityAddTraits(isHighlighted ? .isSelected : [])
            if entry.count < total {
                button("plus.circle", KeywordText.complete(entry, total), key: "Return", isAdding: true) {
                    model.changeKeyword(.add([.existing(entry.id)]), of: $0)
                }
            }
            button("minus.circle", KeywordText.remove(entry), key: "Delete") {
                model.changeKeyword(.remove(entry.id), of: $0)
            }
        }
        .keywordRow(isHighlighted: isHighlighted)
        .keywordListRow(model: model, keywordID: entry.id)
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
        _ symbol: String, _ name: String, key: String, isAdding: Bool = false, action: @escaping (PhotosMeant) -> Void
    ) -> some View {
        let isRefused = isAdding && model.cannotGetKeywords
        return PhotoButton(model: model, action: action) {
            Image(systemName: symbol)
                .frame(minWidth: 20, minHeight: 20)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(!model.enablesPhotoChanges || isRefused)
        .help(isRefused ? KeywordText.cantGetKeywords : "\(name) (\(key))")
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

#Preview("A file that can't get keywords") {
    let model = PreviewFixtures.makeModel()
    model.showsRightPanel = true
    let contents = model.folderContents
    model.selectItem(contents?.snapshot.itemIDs.first { contents?.loadedItems[$0]?.canGetKeywords == false })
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
