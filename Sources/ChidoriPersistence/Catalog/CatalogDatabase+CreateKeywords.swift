import GRDB
import ChidoriDomain

/// What `createKeywords` made or found.
public struct CreatedKeywords: Equatable, Sendable {
    /// The keyword at the end of each path, in the order of the paths.
    public let keywordIDs: [Int64]
    /// Those that weren't there before, parents before what is in them.
    public let newKeywords: [Keyword]
}

/// The names that can't become keywords. None of the others was created either.
public struct RefusedKeywordNames: Error, Equatable, Sendable {
    public struct Refusal: Equatable, Sendable {
        /// The position of the path among those that were asked for.
        public let path: Int
        /// The position of the name in its path.
        public let level: Int
        public let reason: KeywordTextError
    }

    public let refusals: [Refusal]
}

/// Keywords without photos, for `Tools/LightCraftTakeover` only (#470). The app doesn't use
/// it, so there is no port for it.
extension CatalogDatabase {
    /// Finds the keyword at the end of each path, such as `["Italy", "Rome"]`, and creates what
    /// is missing on the way to it. An existing one keeps its spelling.
    ///
    /// Throws `RefusedKeywordNames` if a name can't be a keyword, before anything is written.
    public func createKeywords(_ paths: [[String]]) throws -> CreatedKeywords {
        var refusals: [RefusedKeywordNames.Refusal] = []
        var choices: [KeywordChoice] = []
        for (position, path) in paths.enumerated() {
            var names: [KeywordName] = []
            for (level, name) in path.enumerated() {
                do {
                    names.append(try KeywordName(name))
                } catch let error as KeywordTextError {
                    refusals.append(.init(path: position, level: level, reason: error))
                }
            }
            if let first = names.first {
                choices.append(.new(KeywordPath(first, Array(names.dropFirst())), inside: nil))
            } else if path.isEmpty {
                refusals.append(.init(path: position, level: 0, reason: .emptyName))
            }
        }
        guard refusals.isEmpty else { throw RefusedKeywordNames(refusals: refusals) }
        return try writeKeywords { db in
            var newKeywords: [Keyword] = []
            let keywordIDs = try choices.map { try Self.findOrCreateKeyword(db, $0, newKeywords: &newKeywords) }
            return CreatedKeywords(keywordIDs: keywordIDs, newKeywords: newKeywords)
        }
    }
}
