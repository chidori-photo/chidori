import Foundation

/// Typed reasons an untrusted path cannot become a `RelativePath`.
public enum PathError: Error, Equatable, Sendable {
    case empty
    case absolute
    case containsNUL
    case currentOrParentComponent(String)
}

/// A path relative to the catalog's root folder.
///
/// Two forms are kept (decision 0007 / domain invariant D4):
/// - `displayPath` preserves the spelling the user and disk see. It is never
///   Unicode-normalized or lowercased.
/// - `canonicalKey` is built from Unicode NFC plus locale-independent case
///   folding with single `/` separators. Uniqueness and comparisons use it.
///
/// Only `/` is a separator. A backslash is a legal character in a macOS file
/// name and stays part of the name.
public struct RelativePath: Hashable, Sendable {
    /// The path with original component spelling and single `/` separators.
    public let displayPath: String

    /// The normalized comparison key (NFC, folded case, single `/` separators).
    public let canonicalKey: String

    /// A fixed POSIX locale makes case folding independent of the user's
    /// system locale (for example, Turkish dotted-I casing).
    private static let caseFoldLocale = Locale(identifier: "en_US_POSIX")

    /// The separator as a Unicode scalar, not a grapheme cluster.
    ///
    /// Swift `Character` groups a `/` with a following combining mark into one
    /// grapheme, so `raw.hasPrefix("/")` or `raw.split(separator: "/")` would
    /// miss that slash. Separators are therefore matched on `unicodeScalars`.
    private static let slash: Unicode.Scalar = "/"

    /// Parses a relative path from untrusted input.
    ///
    /// Repeated and trailing `/` separators are collapsed. The path is rejected
    /// when it is empty, starts with `/`, contains a NUL character, or uses
    /// `.` or `..` as a folder/file name.
    public init(_ raw: String) throws {
        guard !raw.isEmpty else {
            throw PathError.empty
        }
        guard raw.unicodeScalars.first != Self.slash else {
            throw PathError.absolute
        }
        guard !raw.utf8.contains(UInt8(0)) else {
            throw PathError.containsNUL
        }

        // Split on the `/` scalar itself. Building each component from scalars
        // preserves every code point (including NFD sequences), while repeated
        // and trailing separators produce no empty component.
        var components: [String] = []
        var current = ""
        for scalar in raw.unicodeScalars {
            if scalar == Self.slash {
                if !current.isEmpty {
                    try Self.validateComponent(current)
                    components.append(current)
                    current = ""
                }
            } else {
                current.unicodeScalars.append(scalar)
            }
        }
        if !current.isEmpty {
            try Self.validateComponent(current)
            components.append(current)
        }
        guard !components.isEmpty else {
            throw PathError.empty
        }

        displayPath = components.joined(separator: "/")
        canonicalKey = components.map(Self.canonicalComponent).joined(separator: "/")
    }

    /// Rejects the special relative-path components `.` and `..`.
    private static func validateComponent(_ component: String) throws {
        if component == "." || component == ".." {
            throw PathError.currentOrParentComponent(component)
        }
    }

    /// NFC-normalizes and case-folds one path component, then NFC-normalizes
    /// again so the key is stable regardless of the input's normalization.
    private static func canonicalComponent(_ component: String) -> String {
        let nfc = component.precomposedStringWithCanonicalMapping
        let folded = nfc.folding(options: [.caseInsensitive], locale: caseFoldLocale)
        return folded.precomposedStringWithCanonicalMapping
    }
}
