import SwiftUI
import ChidoriDomain

/// The list for choosing keywords: those that are chosen, and a field to find others.
///
/// It is a popover, so the bar stays one row in the narrowest window. Escape closes it,
/// and the photos have the keyboard again.
struct FilterKeywordList: View {
    let model: AppModel

    var body: some View {
        let chosen = model.filtering.chosen
        VStack(alignment: .leading, spacing: 8) {
            ForEach(FilterText.keywords(chosen, in: model.keywordTree), id: \.id) { keyword in
                FilterKeywordButton(model: model, id: keyword.id, name: keyword.name)
            }
            KeywordFinder(
                keywords: model.keywordTree, chosen: chosen.keywordIDs, fieldName: "Keyword to filter by", goesOn: true,
                onChoose: { model.toggleFilterKeyword($0) }, onClose: close)
            if model.keywordTree == nil, model.keywordList.couldNotRead {
                Text(KeywordText.notRead)
                Button("Try Again") {
                    Task {
                        await model.readKeywordTree()
                        // The same text stays, so nothing else tells that it failed again.
                        if model.keywordTree == nil, model.keywordList.couldNotRead {
                            Announcement.post(KeywordText.notRead)
                        }
                    }
                }
                .accessibilityLabel("Try Again to Read the Keywords")
            }
        }
        .font(.role(.explanation))
        .padding(12)
        .frame(width: 320, alignment: .leading)
        // Also while a button has the keyboard.
        .onExitCommand(perform: close)
        .task {
            // Load the keywords if nobody has yet, or retry after a failed read.
            if model.keywordTree == nil || model.keywordList.couldNotRead
                || model.keywordTreeReads.revision != model.keywordRevision {
                await model.readKeywordTree(force: model.keywordTree == nil || model.keywordList.couldNotRead)
            }
        }
    }

    private func close() { model.filtering.isChoosingKeywords = false }
}

#if DEBUG
#Preview("Choosing keywords") {
    let model = PreviewFixtures.makeModel()
    model.toggleFilterKeyword(1)
    return FilterKeywordList(model: model)
}
#endif
