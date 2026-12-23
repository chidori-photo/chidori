import SwiftUI

/// The panel on the right, with collapsible sections as in Lightroom Classic. It is the
/// same next to the grid and next to Loupe view.
struct RightPanel: View {
    /// Room for the widest sidebar (300), the photos (410) and the widest panel (300).
    static let smallestWindowWidth: CGFloat = 1_010

    let model: AppModel

    /// What the keywords are read again for.
    private struct Request: Equatable {
        /// SwiftUI keeps the panel's content while it is hidden.
        let isShown: Bool
        let itemIDs: Set<Int64>
        /// A check of the folder can have moved keywords to one of its photos.
        let revision: Int
        let retries: Int
    }

    var body: some View {
        // `@Bindable` makes bindings to the properties of an observable object.
        @Bindable var model = model
        List {
            Section("Keywording", isExpanded: $model.expandsKeywording) {
                KeywordingRows(model: model)
            }
        }
        // Gives the sections a triangle to collapse them.
        .listStyle(.sidebar)
        .accessibilityLabel("Keywords of the selection")
        // Another request cancels the one before.
        .task(id: Request(
            isShown: model.showsRightPanel,
            itemIDs: model.itemsForKeywords,
            revision: model.folderSnapshotRevision,
            retries: model.keywordRetries
        )) {
            if model.showsRightPanel {
                await model.readSelectionKeywords()
            }
        }
    }
}

/// The keywords of the selection, or why there are none.
private struct KeywordingRows: View {
    let model: AppModel

    var body: some View {
        let total = model.itemsForKeywords.count
        if total == 0 {
            Text(KeywordText.nothingSelected)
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
        ForEach(entries) { entry in
            HStack(alignment: .firstTextBaseline) {
                // Wraps, so that a deep path can be read.
                Text(entry.path)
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
        }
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
