import Foundation

/// Typed reasons why typed text can't become keywords.
public enum KeywordTextError: Error, Equatable, Sendable {
    /// Nothing is left of a name without its spaces.
    case emptyName
    /// The name has a character that separates names or is kept for later.
    case forbiddenCharacter(String)
    /// A name is missing next to a `>`, as in `Italy >`.
    case incompletePath
    /// Several keywords have the typed name, so the user has to pick one.
    case severalMatches([Keyword])
}

/// A valid name of a keyword (domain invariant D10, decision 0021).
///
/// Like `RelativePath`, it keeps two forms: `text` to show and `canonicalText` to
/// compare, so that "rome" and "Rome" are one name.
public struct KeywordName: Hashable, Sendable {
    /// The spelling as typed, in NFC and without superfluous spaces.
    public let text: String
    /// The same in NFC with folded case. Accents stay, so "Cafe" isn't "Café".
    public let canonicalText: String

    /// `,` and `;` separate keywords, `>` nests them, and `<` has no meaning yet.
    /// SQLite ends a text at a NUL character, so the rest of the name would be lost.
    static let forbidden: Set<Unicode.Scalar> = [",", ";", "<", ">", "\0"]

    public init(_ typed: String) throws {
        // NFC comes first, because it turns U+037E, the Greek question mark, into
        // a semicolon. Scalars instead of characters, because a comma followed by
        // a combining accent is another `Character`, but still has the comma.
        let scalars = typed.precomposedStringWithCanonicalMapping.unicodeScalars
        if let found = scalars.first(where: Self.forbidden.contains) {
            throw KeywordTextError.forbiddenCharacter(String(found))
        }
        text = Self.withSingleSpaces(scalars)
        guard !text.isEmpty else {
            throw KeywordTextError.emptyName
        }
        canonicalText = CanonicalText.folded(text)
    }

    /// Removes spaces at the ends. Any other run of spaces, tabs or line breaks
    /// becomes one space.
    static func withSingleSpaces(_ scalars: String.UnicodeScalarView) -> String {
        scalars.split(whereSeparator: \.properties.isWhitespace).map { String($0) }.joined(separator: " ")
    }
}

/// One typed keyword with the ones it is nested in, such as `Italy > Rome`.
public struct KeywordPath: Hashable, Sendable {
    // Two properties instead of one array, which could be empty.
    public let first: KeywordName
    public let rest: [KeywordName]

    public var names: [KeywordName] { [first] + rest }

    public init(_ first: KeywordName, _ rest: [KeywordName] = []) {
        self.first = first
        self.rest = rest
    }

    /// Reads typed text such as `Italy > Rome, Family`.
    ///
    /// Empty parts of the list are skipped. A name missing next to a `>` throws, so
    /// that nothing is created from half of what the user meant.
    public static func list(in typed: String) throws -> [KeywordPath] {
        // NFC first, for the same reason as in `KeywordName`.
        try typed.precomposedStringWithCanonicalMapping.unicodeScalars
            .split { $0 == "," || $0 == ";" }
            .filter { !$0.allSatisfy(\.properties.isWhitespace) }
            .map { part in
                let names = try part.split(separator: ">", omittingEmptySubsequences: false).map { name in
                    do {
                        return try KeywordName(String(name))
                    } catch KeywordTextError.emptyName {
                        throw KeywordTextError.incompletePath
                    }
                }
                // Without omitting empty parts, `split` returns at least one.
                return KeywordPath(names[0], Array(names.dropFirst()))
            }
    }
}
