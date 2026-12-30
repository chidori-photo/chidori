/// The text that a rule looks for in the path of an item, such as `/Winter/` (decision 0023).
///
/// The path it looks at has the folders below the root folder and the filename, with a slash
/// before each: `/Winter/Day/a.jpg`. So `/Winter/` means a whole folder name, also of the
/// first folder. The names of the root folder and of those above it are no part of it,
/// because every item has them.
///
/// Like `RelativePath`, it keeps two forms: `text` to show and `canonicalText` to compare.
/// Two path texts are equal and hash alike when their canonical texts are, so spelling only for
/// display, such as `Winter` or `winter`, makes no difference.
public struct PathText: Hashable, Sendable {
    /// In bytes of UTF-8. It is longer than any name, and keeps the stored rules of a
    /// collection short enough to be read again (`StoredRule.maxTextLength`).
    public static let maxLength = 400

    /// The spelling as typed, but with only one of several slashes in a row, as in a path.
    /// Spaces stay, because they are part of names.
    public let text: String
    /// The same in the form of `RelativePath.canonicalKey`. Accents stay, so "Cafe" isn't
    /// "Café".
    public let canonicalText: String

    /// Nil if the text is too long, has nothing visible besides slashes, or has a character
    /// that only comes along when text is pasted. An empty text and a slash are in every path.
    ///
    /// Such characters are line breaks, tabs, and what the name of a keyword leaves out, such
    /// as zero-width spaces. Nobody would see why the rule finds nothing. They are refused
    /// here, not removed, so that a stored text always means what it says. Joiners and
    /// variation selectors stay, because filenames with emoji have them.
    public init?(_ typed: String) {
        guard typed.utf8.count <= Self.maxLength else { return nil }
        // Scalars instead of characters, because a slash followed by a combining accent is
        // another `Character`, but still separates two names.
        var scalars = String.UnicodeScalarView()
        for scalar in typed.unicodeScalars where scalar != "/" || scalars.last != "/" {
            guard !KeywordName.isRemoved(scalar), !Self.isLineBreakOrControl(scalar) else { return nil }
            scalars.append(scalar)
        }
        guard !KeywordName.cleaned(String(scalars.filter { $0 != "/" })).isEmpty else { return nil }
        text = String(scalars)
        // Each name for itself, as in `RelativePath`.
        canonicalText = scalars.split(separator: "/", omittingEmptySubsequences: false)
            .map { CanonicalText.folded(String($0)) }
            .joined(separator: "/")
    }

    /// Whether the text can be found in the path of something in a folder only because of that folder's
    /// own name, so that another name or place can change what the rule finds.
    ///
    /// - Parameter path: The folder's canonical path in the form that rules look at: `/winter/day`.
    func isAbout(folderAt path: String) -> Bool {
        let slash = UInt8(ascii: "/")
        let path = Array(path.utf8)
        let text = Array(canonicalText.utf8)
        guard let nameStart = path.lastIndex(of: slash).map({ $0 + 1 }) else { return false }
        return path.indices.contains { start in
            let rest = path[start...]
            return start + text.count > nameStart
                // It ends in the name, or goes on with what is in the folder.
                && (rest.starts(with: text) || text.starts(with: rest) && text[rest.count] == slash)
        }
    }

    /// A tab is a control character too. U+2028 and U+2029 separate lines and paragraphs.
    private static func isLineBreakOrControl(_ scalar: Unicode.Scalar) -> Bool {
        [.control, .lineSeparator, .paragraphSeparator].contains(scalar.properties.generalCategory)
    }

    public static func == (lhs: PathText, rhs: PathText) -> Bool {
        lhs.canonicalText == rhs.canonicalText
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(canonicalText)
    }
}
