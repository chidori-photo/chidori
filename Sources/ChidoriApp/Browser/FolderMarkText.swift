import ChidoriDomain

/// How the folder tree and the folder's header show a `FolderMark`. Each mark has
/// a shape of its own, so none depends on color.
extension FolderMark {
    /// The words for the tooltip, VoiceOver and the folder's header.
    var text: String {
        switch self {
        case .notIndexed: return "Not indexed"
        case .partlyIndexed: return "Partly indexed"
        case .indexing: return "Indexing"
        case .indexed: return "Indexed"
        case .needsALook(.missing): return "Missing"
        case .needsALook(.unreadable): return "Couldn't be read"
        case .needsALook(.mayHaveChanged): return "May have changed"
        }
    }

    var outlineMark: OutlineMark {
        Self.outlineMarks[self] ?? OutlineMark(shape: shape, text: text)
    }

    /// One shared object for each mark; see `OutlineMark`.
    private static let outlineMarks: [FolderMark: OutlineMark] = {
        let all = [notIndexed, partlyIndexed, indexing, indexed] + Reason.allCases.map { needsALook($0) }
        return Dictionary(uniqueKeysWithValues: all.map {
            ($0, OutlineMark(shape: $0.shape, text: $0.text))
        })
    }()

    private var shape: OutlineMark.Shape {
        switch self {
        case .notIndexed: return .symbol("circle")
        case .partlyIndexed: return .symbol("circle.lefthalf.filled")
        case .indexing: return .progress
        case .indexed: return .symbol("circle.fill")
        case .needsALook: return .symbol("exclamationmark.triangle")
        }
    }
}
