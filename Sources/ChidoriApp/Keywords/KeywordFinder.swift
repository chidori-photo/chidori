import SwiftUI
import ChidoriDomain

/// A row of a list that finds keywords.
struct KeywordFinderRow: Identifiable, Equatable {
    /// Nil for the top level, which Move Keyword… offers above the keywords.
    let keywordID: Int64?
    /// As in `Italy > Rome`.
    let path: String

    var id: Int64? { keywordID }
}

/// The keywords that fit a text. They come from the keywords in memory, so typing reads nothing.
struct KeywordMatches: Equatable {
    let rows: [KeywordFinderRow]
    /// How many others fit, or why none is there. Nil if there is nothing to say.
    let line: String?

    /// - Parameters:
    ///   - keywords: Nil until they have been read.
    ///   - chosen: Those that aren't offered, because they are chosen already.
    init(for text: String, in keywords: KeywordTree?, leavingOut chosen: Set<Int64> = []) {
        let fitting = keywords?.suggestions(for: text) ?? []
        let found = fitting.filter { !chosen.contains($0.id) }
        rows = found.prefix(KeywordSuggestions.limit).map {
            KeywordFinderRow(keywordID: $0.id, path: FilterText.keyword($0.id, in: keywords))
        }
        line = if keywords?.keywords.isEmpty == true {
            KeywordText.noneExist
        } else if found.count > rows.count {
            KeywordText.hidden(found.count - rows.count)
        } else if keywords == nil || !found.isEmpty || text.allSatisfy(\.isWhitespace) {
            nil
        } else {
            fitting.isEmpty ? KeywordText.noneFound : KeywordText.noOtherFound
        }
    }
}

/// What is typed to find a keyword, and which row Return would choose.
struct KeywordSearch: Equatable {
    var typed = "" {
        didSet {
            if typed != oldValue {
                index = 0
            }
        }
    }
    private(set) var index = 0

    /// The arrow keys stop at the first and the last one.
    mutating func move(by step: Int, in rows: [KeywordFinderRow]) {
        index = min(max(0, index + step), max(0, rows.count - 1))
    }
}

/// Finds a keyword by typing: the field, the keywords that fit, and a line that says how many more
/// there are or why there is none. The keyboard stays in the field, where the arrow keys go through
/// the keywords, Return chooses one, and Escape closes the list.
struct KeywordFinder: View {
    /// Nil until they have been read.
    let keywords: KeywordTree?
    /// Those that aren't offered.
    var chosen: Set<Int64> = []
    let fieldName: String
    /// Whether the next one can be typed after one is chosen. Otherwise the list is about to close.
    var goesOn = false
    let onChoose: (Int64) -> Void
    let onClose: () -> Void

    @State private var search = KeywordSearch()
    @State private var field = KeywordFieldFocus()

    var body: some View {
        let matches = KeywordMatches(for: search.typed, in: keywords, leavingOut: chosen)
        let highlighted = matches.rows.indices.contains(search.index) ? matches.rows[search.index] : nil
        VStack(alignment: .leading, spacing: 8) {
            KeywordTextField(
                text: search.typed, label: fieldName, help: KeywordText.finderHelp, focus: field, isSearch: true,
                onChange: { search.typed = $0 },
                onMove: { forward in
                    search.move(by: forward ? 1 : -1, in: matches.rows)
                    // The field keeps the keyboard, so VoiceOver doesn't go to the row by itself.
                    if matches.rows.indices.contains(search.index) {
                        Announcement.post(matches.rows[search.index].path)
                    }
                    return true
                },
                onReturn: {
                    if let highlighted, !NSApplication.shared.isKeyHeldDown {
                        choose(highlighted)
                    }
                },
                onDelete: { false },
                onEscape: onClose,
                onLeave: {}
            )
            if !matches.rows.isEmpty || matches.line != nil {
                KeywordFinderList(
                    rows: matches.rows, highlighted: highlighted, line: matches.line, onChoose: choose)
            }
        }
        // Not those of what the list belongs to, such as the small ones of the filter bar.
        .font(.role(.text))
        .controlSize(.regular)
        .onAppear { field.takeKeyboard() }
    }

    private func choose(_ row: KeywordFinderRow) {
        row.keywordID.map(onChoose)
        if goesOn {
            search.typed = ""
            field.show("")
            field.takeKeyboard()
        }
    }
}

/// The rows to choose from, and the line below them, which stays in view. The highlighted row does
/// too.
struct KeywordFinderList: View {
    let rows: [KeywordFinderRow]
    let highlighted: KeywordFinderRow?
    /// Whether Return chooses the highlighted one.
    var takesReturn = true
    let line: String?
    /// Whether it is always as high as it can get, so that nothing below it moves.
    var hasFixedHeight = false
    let onChoose: (KeywordFinderRow) -> Void

    /// Nine rows of one line each, the line below them, and the margins. Longer paths scroll.
    private static let maxHeight: CGFloat = 234
    private static let rowHeight: CGFloat = 22
    private static let margin: CGFloat = 7

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if !rows.isEmpty {
                scrollingRows
                    .frame(maxHeight: Self.maxHeight - 2 * Self.margin - (line == nil ? 0 : Self.rowHeight))
                    // As high as its rows, up to that.
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let line {
                Text(line)
                    .font(.role(.explanation))
                    .monospacedDigit()
                    .padding(.vertical, 3)
                    .padding(.horizontal, 10)
            }
        }
        .padding(.vertical, Self.margin)
        .frame(maxWidth: .infinity, minHeight: hasFixedHeight ? Self.maxHeight : nil, alignment: .topLeading)
        .background(Color(nsColor: .tertiarySystemFill), in: .rect(cornerRadius: 8))
    }

    private var scrollingRows: some View {
        ScrollViewReader { scrolling in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(rows) { row in
                        let isHighlighted = row == highlighted
                        KeywordChoiceButton(
                            path: row.path, isHighlighted: isHighlighted, takesReturn: isHighlighted && takesReturn,
                            spoken: row.path
                        ) { onChoose(row) }
                    }
                }
                .padding(.horizontal, 10)
            }
            .onChange(of: highlighted) { _, row in
                if let row {
                    scrolling.scrollTo(row.id)
                }
            }
        }
    }
}

#if DEBUG
#Preview("Finding a keyword") {
    let model = PreviewFixtures.makeModel()
    KeywordFinder(
        keywords: try? model.environment?.photoKeywords.all(), fieldName: "Keyword for the rule",
        onChoose: { _ in }, onClose: {})
        .padding(12)
        .frame(width: 320)
}
#endif
