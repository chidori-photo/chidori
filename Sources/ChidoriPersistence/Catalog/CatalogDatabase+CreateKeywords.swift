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
    public func createKeywords(_ paths: [[String]]) throws -> CreatedKeywords {
        CreatedKeywords(keywordIDs: [], newKeywords: [])
    }
}
