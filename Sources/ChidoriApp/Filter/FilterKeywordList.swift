import SwiftUI
import ChidoriDomain

/// The list for choosing keywords: those that are chosen, a field to type in, and
/// suggestions that show where a nested one belongs.
///
/// It is a popover, so the bar stays one row in the narrowest window. Escape closes it,
/// and the photos have the keyboard again.
struct FilterKeywordList: View {
    let model: AppModel

    @State private var search = KeywordSearch()
    @FocusState private var isTyping: Bool

    var body: some View {
        let chosen = model.filtering.chosen
        let suggestions = search.matches(in: model.keywordTree, leavingOut: chosen.keywordIDs).rows
        VStack(alignment: .leading, spacing: 8) {
            ForEach(FilterText.keywords(chosen, in: model.keywordTree), id: \.id) { keyword in
                FilterKeywordButton(model: model, id: keyword.id, name: keyword.name)
            }
            TextField("Type a keyword", text: $search.typed)
                .textFieldStyle(.roundedBorder)
                .focused($isTyping)
                .accessibilityLabel("Keyword to filter by")
                .onKeyPress(keys: [.downArrow, .upArrow]) { press in
                    move(by: press.key == .downArrow ? 1 : -1, in: suggestions)
                    return .handled
                }
                .onSubmit {
                    if search.index < suggestions.count {
                        choose(suggestions[search.index])
                    }
                }
            if suggestions.isEmpty {
                if let hint {
                    Text(hint)
                }
                if model.keywordTree == nil, model.keywordList.couldNotRead {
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
            } else {
                list(suggestions)
            }
        }
        .font(.role(.explanation))
        .padding(12)
        .frame(width: 300, alignment: .leading)
        .onExitCommand {
            model.filtering.isChoosingKeywords = false
        }
        .task {
            isTyping = true
            // Load the keywords if nobody has yet, or retry after a failed read.
            if model.keywordTree == nil || model.keywordList.couldNotRead
                || model.keywordTreeReads.revision != model.keywordRevision {
                await model.readKeywordTree(force: model.keywordTree == nil || model.keywordList.couldNotRead)
            }
        }
    }

    /// Why there is nothing to choose from.
    private var hint: String? {
        guard let keywords = model.keywordTree else {
            return model.keywordList.couldNotRead ? KeywordText.notRead : nil
        }
        if keywords.keywords.isEmpty {
            return "There are no keywords yet."
        }
        return search.typed.isEmpty ? nil : "No other keyword has this in its name."
    }

    private func list(_ suggestions: [KeywordFinderRow]) -> some View {
        ScrollViewReader { scrolling in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(suggestions.enumerated()), id: \.element.id) { index, suggestion in
                        row(suggestion, isNext: index == search.index)
                    }
                }
            }
            .onChange(of: search.index) { _, index in
                if index < suggestions.count {
                    scrolling.scrollTo(suggestions[index].id)
                }
            }
        }
        .frame(maxHeight: 220)
        // As high as its rows, up to that.
        .fixedSize(horizontal: false, vertical: true)
    }

    private func row(_ suggestion: KeywordFinderRow, isNext: Bool) -> some View {
        Button {
            choose(suggestion)
        } label: {
            Text(suggestion.path)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .foregroundStyle(isNext ? AnyShapeStyle(Color(nsColor: .selectedMenuItemTextColor)) : AnyShapeStyle(.primary))
                .background(
                    isNext ? Color(nsColor: .selectedContentBackgroundColor) : .clear,
                    in: RoundedRectangle(cornerRadius: 5)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isNext ? .isSelected : [])
    }

    private func move(by step: Int, in suggestions: [KeywordFinderRow]) {
        search.move(by: step, in: suggestions)
        // The field keeps the keyboard, so VoiceOver doesn't go to the row by itself.
        if search.index < suggestions.count {
            Announcement.post(suggestions[search.index].path)
        }
    }

    /// The field stays ready for the next keyword.
    private func choose(_ suggestion: KeywordFinderRow) {
        suggestion.keywordID.map(model.toggleFilterKeyword)
        search.typed = ""
        isTyping = true
    }
}

#if DEBUG
#Preview("Choosing keywords") {
    let model = PreviewFixtures.makeModel()
    model.toggleFilterKeyword(1)
    return FilterKeywordList(model: model)
}
#endif
