import Foundation

/// Typed reasons why typed text can't become keywords.
public enum KeywordTextError: Error, Equatable, Sendable {
    /// Nothing visible is left of a name.
    case emptyName
    /// The name has a character that separates names or is kept for later.
    case forbiddenCharacter(String)
    /// A name is missing next to a `>`, as in `Italy >`.
    case incompletePath
}

/// A name that can get a number when it is taken.
public protocol NumberableName {
    var text: String { get }
    init(_ typed: String) throws
}

public extension NumberableName {
    /// This name, or if that is taken, the first free one with a number, such as "Rome 2".
    func firstFree(_ isTaken: (Self) throws -> Bool) throws -> Self {
        var name = self
        var number = 2
        while try isTaken(name) {
            name = try Self("\(text) \(number)")
            number += 1
        }
        return name
    }
}

/// A valid name of a keyword (domain invariant D10, decision 0021).
///
/// Like `RelativePath`, it keeps two forms: `text` to show and `canonicalText` to
/// compare, so that "rome" and "Rome" are one name.
public struct KeywordName: NumberableName, Hashable, Sendable {
    /// The spelling as typed, in NFC, without invisible characters and superfluous spaces.
    public let text: String
    /// The same in NFC with folded case. Accents stay, so "Cafe" isn't "Café".
    public let canonicalText: String

    /// `,` and `;` separate keywords, `>` nests them, and `<` has no meaning yet.
    static let forbidden: Set<Unicode.Scalar> = [",", ";", "<", ">"]

    public init(_ typed: String) throws {
        text = Self.cleaned(typed)
        // Scalars instead of characters, because a comma followed by a combining
        // accent is another `Character`, but still has the comma.
        if let found = text.unicodeScalars.first(where: Self.forbidden.contains) {
            throw KeywordTextError.forbiddenCharacter(String(found))
        }
        guard !text.isEmpty else {
            throw KeywordTextError.emptyName
        }
        canonicalText = Self.comparable(text)
    }

    /// Cleaned text as names are compared. Joiners and variation selectors only change
    /// how a character looks, so "❤" is the same name in color and in black.
    static func comparable(_ cleaned: String) -> String {
        let scalars = cleaned.unicodeScalars.filter { !isJoinerOrVariation($0) }
        return CanonicalText.folded(String(scalars))
    }

    /// Removes what nobody can see, such as the zero-width spaces and NUL characters in
    /// text from the web. Of the spaces, tabs and line breaks between two words, one
    /// space is left.
    static func cleaned(_ typed: String) -> String {
        // NFC comes afterwards, because an accent can now follow its letter. It also
        // turns U+037E, the Greek question mark, into a semicolon.
        String(typed.unicodeScalars.filter { !isRemoved($0) })
            .precomposedStringWithCanonicalMapping.unicodeScalars
            .split(whereSeparator: \.properties.isWhitespace)
            // A joiner alone is no word.
            .filter { !$0.allSatisfy(\.properties.isDefaultIgnorableCodePoint) }
            .map { String($0) }
            .joined(separator: " ")
    }

    /// Control characters, and those that Unicode calls default-ignorable: a program
    /// that doesn't know them shows nothing. Tabs and line breaks count as spaces.
    /// `PathText` refuses the same ones.
    static func isRemoved(_ scalar: Unicode.Scalar) -> Bool {
        if scalar.properties.generalCategory == .control {
            return !scalar.properties.isWhitespace
        }
        // The tag characters are the letters in flags such as those of England and Scotland.
        return scalar.properties.isDefaultIgnorableCodePoint
            && !isJoinerOrVariation(scalar) && !("\u{E0020}"..."\u{E007F}").contains(scalar)
    }

    /// Emoji and some scripts need them. U+200C keeps letters apart, U+200D joins them,
    /// and a variation selector picks one of several looks.
    private static func isJoinerOrVariation(_ scalar: Unicode.Scalar) -> Bool {
        scalar == "\u{200C}" || scalar == "\u{200D}" || scalar.properties.isVariationSelector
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

    /// Separates the part that the user is typing, which is the last one of the list,
    /// from everything before it.
    public static func splittingLastPart(of typed: String) -> (before: String, last: String) {
        let scalars = typed.precomposedStringWithCanonicalMapping.unicodeScalars
        let start = scalars.lastIndex { $0 == "," || $0 == ";" }.map(scalars.index(after:)) ?? scalars.startIndex
        return (String(scalars[..<start]), String(scalars[start...]))
    }

    /// Reads typed text such as `Italy > Rome, Family`.
    ///
    /// Empty parts of the list are skipped. A name missing next to a `>` throws, so
    /// that nothing is created from half of what the user meant.
    public static func list(in typed: String) throws -> [KeywordPath] {
        // NFC first, because it turns the Greek question mark into a semicolon.
        try typed.precomposedStringWithCanonicalMapping.unicodeScalars
            .split { $0 == "," || $0 == ";" }
            .filter { !KeywordName.cleaned(String($0)).isEmpty }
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
