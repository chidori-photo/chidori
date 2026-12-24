import SwiftUI

/// The panel on the right, with collapsible sections as in Lightroom Classic. It is the
/// same next to the grid and next to Loupe view.
struct RightPanel: View {
    static let width: CGFloat = 240
    /// Room for the widest sidebar (300), the photos (410), the panel and the lines
    /// between them.
    static let smallestWindowWidth: CGFloat = 960

    private static let fieldID = "keywordField"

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

    var body: some View {
        let request = Request(
            itemIDs: model.itemsForKeywords,
            revision: model.folderSnapshotRevision,
            keywordRevision: model.keywordRevision,
            retries: model.keywordRetries
        )
        // `@Bindable` makes bindings to the properties of an observable object.
        @Bindable var model = model
        return ScrollViewReader { scrolling in
            List {
                Section("Keywording", isExpanded: $model.expandsKeywording) {
                    KeywordField(model: model)
                        .id(Self.fieldID)
                    KeywordingRows(model: model)
                    RecentKeywordRows(model: model)
                        .lineLimit(nil)
                    ChosenKeywordRow(model: model)
                        .lineLimit(nil)
                }
            }
            .onChange(of: model.keywordFieldRequest) {
                scrolling.scrollTo(Self.fieldID)
            }
        }
        // Gives the sections a triangle to collapse them.
        .listStyle(.sidebar)
        .accessibilityLabel("Keywords of the selection")
        // Another request cancels the one before.
        .task(id: request) {
            await model.readKeywords(of: request.itemIDs)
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
                if entries.isEmpty {
                    Text(KeywordText.noKeywords)
                }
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
            ForEach(entries) { entry in
                let isHighlighted = entry.id == model.highlightedKeyword?.id
                HStack(alignment: .firstTextBaseline, spacing: 2) {
                    HStack(alignment: .firstTextBaseline) {
                        KeywordPathView(names: entry.names)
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
