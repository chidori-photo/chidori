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

    /// Whether both have the same name under the same parent, so that only one can be there.
    public func hasSamePlace(as other: Keyword) -> Bool {
        parentID == other.parentID && name.canonicalText == other.name.canonicalText
    }
}

/// A keyword to give to photos: one that exists, or one to create for them.
public enum KeywordChoice: Hashable, Sendable {
    case existing(Int64)
    /// Every name of the path that doesn't exist there yet is created, inside the
    /// keyword with this ID or at the top. The photos only get the last one.
    case new(KeywordPath, inside: Int64?)

    /// The keyword with the names of `rest` inside this one, each in the one before.
    public func followed(by rest: some Collection<KeywordName>) -> KeywordChoice {
        guard let first = rest.first else { return self }
        return switch self {
        case .existing(let id): .new(KeywordPath(first, Array(rest.dropFirst())), inside: id)
        case .new(let path, let parent): .new(KeywordPath(path.first, path.rest + rest), inside: parent)
        }
    }
}

/// All keywords, nested without cycles, and with different names under the same
/// parent (domain invariant D10).
///
/// It is built once from what the catalog has and then answers what the user types
/// from memory.
public struct KeywordTree: Equatable, Sendable {
    /// What one part of typed text stands for.
    public enum Match: Equatable, Sendable {
        case one(KeywordChoice)
        /// Several keywords have the first name, so the user has to pick one of these.
        /// `KeywordChoice.followed(by:)` then adds the rest of the part to it.
        case several([KeywordChoice], rest: [KeywordName])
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

    /// The keyword that a choice stands for, or nil if it doesn't exist.
    public func id(of choice: KeywordChoice) -> Int64? {
        switch choice {
        case .existing(let id):
            return keywordsByID[id]?.id
        case .new(let path, let parentID):
            var parentID = parentID
            for name in path.names {
                guard let next = keywordsByName[name.canonicalText]?.first(where: { $0.parentID == parentID }) else {
                    return nil
                }
                parentID = next.id
            }
            return parentID
        }
    }

    /// Finds what the user typed, one match for each part.
    ///
    /// A first name that exists in exactly one place means that keyword, wherever it
    /// is nested. Each further name is only looked for directly inside the one before.
    ///
    /// The parts are matched in order, and what one creates exists for those after it:
    /// in `Italy > Rome, Rome`, both mean the same. If the user has to pick for a part,
    /// it may create its names in several places, and all of them count.
    public func matches(_ paths: [KeywordPath]) -> [Match] {
        // What the parts so far create, by canonical name.
        var new: [String: [KeywordChoice]] = [:]
        var known: Set<[String]> = []
        return paths.map { path in
            let name = path.first.canonicalText
            let found = (keywordsByName[name] ?? []).map { KeywordChoice.existing($0.id) } + (new[name] ?? [])
            let choices = found.isEmpty ? [.new(path, inside: nil)] : found.map { nested(path.rest, in: $0) }
            // Every name on the way to a new keyword is created too.
            for case .new(let path, let parent) in choices {
                var place = [parent.map(String.init) ?? ""]
                for (index, name) in path.names.enumerated() {
                    place.append(name.canonicalText)
                    guard known.insert(place).inserted else { continue }
                    let created = KeywordChoice.new(
                        KeywordPath(path.first, Array(path.rest.prefix(index))), inside: parent)
                    new[name.canonicalText, default: []].append(created)
                }
            }
            return found.count > 1 ? .several(found, rest: path.rest) : .one(choices[0])
        }
    }

    /// Follows the names inside `choice` as far as they exist. The others are new.
    private func nested(_ names: [KeywordName], in choice: KeywordChoice) -> KeywordChoice {
        // Nothing exists inside a new one.
        guard case .existing(var id) = choice else { return choice.followed(by: names) }
        for (index, name) in names.enumerated() {
            guard let nested = keywordsByName[name.canonicalText]?.first(where: { $0.parentID == id }) else {
                return KeywordChoice.existing(id).followed(by: names.dropFirst(index))
            }
            id = nested.id
        }
        return .existing(id)
    }

    private func isNested(_ keyword: Keyword, directlyInside names: [String]) -> Bool {
        var parentID = keyword.parentID
        for name in names.reversed() {
            guard let parent = parentID.flatMap({ keywordsByID[$0] }), parent.name.canonicalText == name else {
                return false
            }
            parentID = parent.parentID
        }
        return true
    }

    /// The keywords whose name has the whole text in it, without regard to case and accents,
    /// or nil if there is nothing visible in the text.
    ///
    /// Unlike in `suggestions(for:)`, the characters that separate names mean nothing. No
    /// name has them, so a text with one finds nothing.
    public func keywords(containing text: String) -> [Keyword]? {
        let cleaned = KeywordName.cleaned(text)
        guard !cleaned.isEmpty else {
            return nil
        }
        let searchText = CanonicalText.foldedWithoutAccents(KeywordName.comparable(cleaned))
        return entries.filter { $0.searchText.contains(searchText) }.map(\.keyword)
    }

    /// The keywords whose name has `typed` in it, without regard to case, accents and
    /// what `KeywordName` leaves out. Those that start with it come first, each group
    /// by name.
    ///
    /// Of a list, only the last part counts, because that is the one being typed. In
    /// `Italy > Ro`, it is `Ro`, and only what is directly inside Italy is suggested.
    /// `Italy >` suggests everything there.
    public func suggestions(for typed: String) -> [Keyword] {
        var names = KeywordPath.splittingLastPart(of: typed).last.unicodeScalars
            .split(separator: ">", omittingEmptySubsequences: false)
            .map { KeywordName.comparable(KeywordName.cleaned(String($0))) }
        let text = CanonicalText.foldedWithoutAccents(names.removeLast())
        guard !text.isEmpty || !names.isEmpty else {
            return []
        }
        let found = entries.filter {
            (text.isEmpty || $0.searchText.contains(text)) && isNested($0.keyword, directlyInside: names)
        }
        return (found.filter { $0.searchText.hasPrefix(text) } + found.filter { !$0.searchText.hasPrefix(text) })
            .map(\.keyword)
    }
}
