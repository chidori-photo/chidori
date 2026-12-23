/// A keyword in the catalog. Its ID identifies it, never its name alone (D10).
public struct Keyword: Hashable, Sendable {
    public let id: Int64
    /// The keyword it is nested in, or nil at the top.
    public let parentID: Int64?
    public let name: KeywordName

    public init(id: Int64, parentID: Int64?, name: KeywordName) {
        self.id = id
        self.parentID = parentID
        self.name = name
    }
}

/// A keyword to give to photos: one that exists, or one to create for them.
public enum KeywordChoice: Hashable, Sendable {
    case existing(Int64)
    /// Every name of the path that doesn't exist there yet is created, inside the
    /// keyword with this ID or at the top. The photos only get the last one.
    case new(KeywordPath, inside: Int64?)
}

/// All keywords, nested without cycles, and with different names under the same
/// parent (domain invariant D10).
///
/// It is built once from what the catalog has and then answers what the user types
/// from memory.
public struct KeywordTree: Equatable, Sendable {
    /// What typed text stands for.
    public enum Match: Equatable, Sendable {
        case one(KeywordChoice)
        /// Several keywords have the name, so the user has to pick one.
        case several([Keyword])
    }

    /// A keyword with its name as suggestions compare it.
    private struct Entry: Equatable, Sendable {
        let keyword: Keyword
        let searchText: String
    }

    /// In the order in which suggestions are shown.
    private let entries: [Entry]
    private let keywordsByID: [Int64: Keyword]
    /// By canonical name, wherever they are nested.
    private let keywordsByName: [String: [Keyword]]

    public var keywords: [Keyword] { entries.map(\.keyword) }

    /// - Throws: `CatalogError.invalidKeywordTree` if two keywords have the same ID, or
    ///   the same name under the same parent, or if a keyword is inside itself or
    ///   inside one that isn't there.
    public init(_ keywords: [Keyword]) throws {
        let children = Dictionary(grouping: keywords, by: \.parentID)
        for siblings in children.values
        where Set(siblings.map(\.name.canonicalText)).count < siblings.count {
            throw CatalogError.invalidKeywordTree
        }
        // Goes down from the top. A cycle, and what is inside it, is never reached.
        var reached = children[nil] ?? []
        var next = 0
        while next < reached.count {
            reached += children[reached[next].id] ?? []
            next += 1
            // Two keywords with one ID would each count the same children.
            guard reached.count <= keywords.count else { throw CatalogError.invalidKeywordTree }
        }
        var keywordsByID: [Int64: Keyword] = [:]
        for keyword in reached {
            guard keywordsByID.updateValue(keyword, forKey: keyword.id) == nil else {
                throw CatalogError.invalidKeywordTree
            }
        }
        guard reached.count == keywords.count else {
            throw CatalogError.invalidKeywordTree
        }
        self.keywordsByID = keywordsByID
        entries = keywords
            .map { Entry(keyword: $0, searchText: CanonicalText.foldedWithoutAccents($0.name.canonicalText)) }
            .sorted { ($0.searchText, $0.keyword.id) < ($1.searchText, $1.keyword.id) }
        keywordsByName = Dictionary(grouping: entries.map(\.keyword), by: \.name.canonicalText)
    }

    public func keyword(id: Int64) -> Keyword? {
        keywordsByID[id]
    }

    /// The keyword with those it is nested in, from the top. Empty if there is none
    /// with this ID.
    public func path(of id: Int64) -> [Keyword] {
        var path: [Keyword] = []
        var next = keywordsByID[id]
        while let keyword = next {
            path.append(keyword)
            next = keyword.parentID.flatMap { keywordsByID[$0] }
        }
        return path.reversed()
    }

    /// Finds what the user typed.
    ///
    /// A first name that exists in exactly one place means that keyword, wherever it
    /// is nested. Each further name is only looked for directly inside the one before.
    public func match(_ path: KeywordPath) -> Match {
        let found = keywordsByName[path.first.canonicalText] ?? []
        guard var keyword = found.first else {
            return .one(.new(path, inside: nil))
        }
        guard found.count == 1 else {
            return .several(found)
        }
        for (index, name) in path.rest.enumerated() {
            guard let nested = keywordsByName[name.canonicalText]?.first(where: { $0.parentID == keyword.id }) else {
                let missing = KeywordPath(name, Array(path.rest.dropFirst(index + 1)))
                return .one(.new(missing, inside: keyword.id))
            }
            keyword = nested
        }
        return .one(.existing(keyword.id))
    }

    /// The keywords whose name has `typed` in it, without regard to case, accents and
    /// what `KeywordName` leaves out. Those that start with it come first, each group
    /// by name.
    public func suggestions(for typed: String) -> [Keyword] {
        let text = CanonicalText.foldedWithoutAccents(KeywordName.comparable(typed))
        guard !text.isEmpty else {
            return []
        }
        let found = entries.filter { $0.searchText.contains(text) }
        return (found.filter { $0.searchText.hasPrefix(text) } + found.filter { !$0.searchText.hasPrefix(text) })
            .map(\.keyword)
    }
}
