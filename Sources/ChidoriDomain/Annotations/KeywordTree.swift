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
        // Stub.
        entries = []
        keywordsByID = [:]
        keywordsByName = [:]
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
        // Stub.
        .several([])
    }

    /// The keywords whose name has `typed` in it, without regard to case and accents.
    /// Those that start with it come first, each group by name.
    public func suggestions(for typed: String) -> [Keyword] {
        // Stub.
        []
    }
}
