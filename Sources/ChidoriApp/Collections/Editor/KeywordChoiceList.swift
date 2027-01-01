import SwiftUI
import ChidoriDomain

/// Finds a keyword by typing, for a rule. The keys are those of the other lists of keywords: the
/// arrows go through the suggestions, Return takes one, and Escape closes the list.
struct KeywordChoiceList: View {
    let keywords: KeywordTree
    /// Gets nil if the user chose none.
    let onChoose: (Int64?) -> Void

    @State private var search = KeywordSearch()
    @State private var field = KeywordFieldFocus()

    var body: some View {
        let suggestions = search.matches(in: keywords).rows
        VStack(alignment: .leading, spacing: 8) {
            KeywordTextField(
                text: search.typed, label: "Keyword for the rule",
                help: "Arrow keys go through the keywords, Return chooses one", focus: field, isSearch: true,
                onChange: { search.typed = $0 },
                onMove: { forward in
                    search.move(by: forward ? 1 : -1, in: suggestions)
                    // The field keeps the keyboard, so VoiceOver doesn't go to the row by itself.
                    if search.index < suggestions.count { Announcement.post(suggestions[search.index].path) }
                    return true
                },
                onReturn: {
                    if search.index < suggestions.count, !NSApplication.shared.isKeyHeldDown {
                        onChoose(suggestions[search.index].keywordID)
                    }
                },
                onDelete: { false },
                onEscape: { onChoose(nil) },
                onLeave: {}
            )
            if suggestions.isEmpty {
                Text(hint)
                    .font(.role(.explanation))
            } else {
                list(suggestions)
            }
        }
        .padding(12)
        .frame(width: 320, alignment: .leading)
        .onAppear { field.takeKeyboard() }
    }

    private var hint: String {
        keywords.keywords.isEmpty ? "There are no keywords yet."
            : search.typed.isEmpty ? "Type a part of its name." : KeywordText.noneFound
    }

    private func list(_ suggestions: [KeywordFinderRow]) -> some View {
        KeywordFinderList(
            rows: suggestions, highlighted: suggestions.indices.contains(search.index) ? suggestions[search.index] : nil
        ) { onChoose($0.keywordID) }
            .frame(maxHeight: 220)
            // As high as its rows, up to that.
            .fixedSize(horizontal: false, vertical: true)
    }
}

#if DEBUG
#Preview {
    if let editor = try? PreviewFixtures.makeEditor(of: nil) {
        KeywordChoiceList(keywords: editor.context.keywords) { _ in }
    }
}
#endif
