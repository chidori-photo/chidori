import ChidoriDomain

/// How the folder tree and the toolbar show a `FolderMark`. Each mark has
/// a shape of its own, so none depends on color. An indexed folder has none, so that the
/// others stand out. What waits for an index job looks like what is known of it, and only
/// the words say that it waits.
extension FolderMark {
    /// The words for the tooltip, VoiceOver and the toolbar's subtitle.
    var text: String {
        switch self {
        case .notIndexed: return "Not indexed"
        case .partlyIndexed: return "Partly indexed"
        case .indexing: return "Indexing"
        case .indexed: return "Indexed"
        case .waiting(.nothing): return "Waiting to be indexed"
        case .waiting(.some): return "Partly indexed, the rest is waiting"
        case .waiting(.everything): return "Indexed, waiting to be indexed again"
        case .needsALook(.missing): return "Missing"
        case .needsALook(.unreadable): return "Couldn't be read"
        case .needsALook(.mayHaveChanged): return "May have changed"
        }
    }

    var outlineMark: OutlineMark {
        Self.outlineMarks[self] ?? OutlineMark(symbolName: symbolName, text: text, isProblem: isProblem)
    }

    /// One shared object for each mark; see `OutlineMark`.
    private static let outlineMarks: [FolderMark: OutlineMark] = {
        let all = [notIndexed, partlyIndexed, indexing, indexed]
            + Coverage.allCases.map { waiting($0) } + Reason.allCases.map { needsALook($0) }
        return Dictionary(uniqueKeysWithValues: all.map {
            ($0, OutlineMark(symbolName: $0.symbolName, text: $0.text, isProblem: $0.isProblem))
        })
    }()

    private var isProblem: Bool {
        switch self {
        case .needsALook(.missing), .needsALook(.unreadable): true
        // chidori checks it by itself, or the user indexes it again.
        case .needsALook(.mayHaveChanged), .notIndexed, .partlyIndexed, .indexing, .indexed, .waiting: false
        }
    }

    private var symbolName: String? {
        switch self {
        case .notIndexed, .waiting(.nothing): return "circle"
        case .partlyIndexed, .waiting(.some): return "circle.lefthalf.filled"
        // Doesn't move. Only the symbol in the window's toolbar does.
        case .indexing: return "arrow.triangle.2.circlepath"
        case .indexed, .waiting(.everything): return nil
        case .needsALook(.mayHaveChanged): return "circle.dashed"
        case .needsALook(.missing), .needsALook(.unreadable): return "exclamationmark.triangle"
        }
    }
}
