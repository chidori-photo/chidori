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
    /// How many others fit.
    let hiddenCount: Int

    /// - Parameters:
    ///   - keywords: Nil until they have been read.
    ///   - chosen: Those that aren't offered, because they are chosen already.
    init(for text: String, in keywords: KeywordTree?, leavingOut chosen: Set<Int64> = [], limit: Int) {
        let found = (keywords?.suggestions(for: text) ?? []).filter { !chosen.contains($0.id) }
        rows = found.prefix(limit).map {
            KeywordFinderRow(keywordID: $0.id, path: FilterText.keyword($0.id, in: keywords))
        }
        hiddenCount = found.count - rows.count
    }
}

/// What is typed to find a keyword, and which row Return would choose.
struct KeywordSearch: Equatable {
    /// More than anybody reads. The rest is found by typing on.
    static let limit = 50

    var typed = "" {
        didSet {
            if typed != oldValue {
                index = 0
            }
        }
    }
    private(set) var index = 0

    func matches(in keywords: KeywordTree?, leavingOut chosen: Set<Int64> = []) -> KeywordMatches {
        KeywordMatches(for: typed, in: keywords, leavingOut: chosen, limit: Self.limit)
    }

    /// The arrow keys stop at the first and the last one.
    mutating func move(by step: Int, in rows: [KeywordFinderRow]) {
        index = min(max(0, index + step), max(0, rows.count - 1))
    }
}

/// The rows to choose from, and a line below them. The highlighted one is in view.
struct KeywordFinderList: View {
    let rows: [KeywordFinderRow]
    let highlighted: KeywordFinderRow?
    /// Whether Return chooses the highlighted one.
    var takesReturn = true
    var line: String?
    var insets = EdgeInsets()
    let onChoose: (KeywordFinderRow) -> Void

    var body: some View {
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
                    if let line {
                        Text(line)
                            .font(.role(.explanation))
                            .monospacedDigit()
                            .padding(.vertical, 3)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(insets)
            }
            .onChange(of: highlighted) { _, row in
                if let row {
                    scrolling.scrollTo(row.id)
                }
            }
        }
    }
}
