// Covers the text in the path in features/collections/smart-collections.feature.
import Testing
import ChidoriDomain

/// "Path contains nothing" and "path contains a slash" would find the whole library.
@Test(arguments: ["", "/", "///", " ", "/ /", "\u{200B}", "/\u{200D}/"])
func aPathTextHasSomethingVisibleBesidesSlashes(typed: String) {
    #expect(PathText(typed) == nil)
}

/// They come along when text is pasted. Nobody would see why the rule finds nothing.
@Test(arguments: ["Winter\n", "\tWinter", "Win\u{0}ter", "\u{7F}Winter"])
func aPathTextHasNoControlCharacters(typed: String) {
    #expect(PathText(typed) == nil)
}

@Test func aPathTextHasALongestLength() {
    #expect(PathText(String(repeating: "a", count: PathText.maxLength)) != nil)
    #expect(PathText(String(repeating: "a", count: PathText.maxLength + 1)) == nil)
    // It counts bytes, and this letter has two.
    #expect(PathText(String(repeating: "é", count: PathText.maxLength / 2)) != nil)
    #expect(PathText(String(repeating: "é", count: PathText.maxLength / 2 + 1)) == nil)
}

/// Compares bytes, because Swift calls two Unicode forms of a text equal.
@Test(arguments: [
    // Slashes at both ends mean something, and spaces are part of names.
    ("/Winter/", "/Winter/", "/winter/"), (" 2.JPG", " 2.JPG", " 2.jpg"), ("Winter  a ", "Winter  a ", "winter  a "),
    // No path has two slashes in a row.
    ("//Winter///Day//", "/Winter/Day/", "/winter/day/"),
    // The text stays as typed. Accents are compared in one form, and never left out.
    ("E\u{301}te\u{301}", "E\u{301}te\u{301}", "\u{E9}t\u{E9}"), ("\u{C9}te", "\u{C9}te", "\u{E9}te"),
    // For Swift, a slash and the accent after it are one character.
    ("A//\u{301}B", "A/\u{301}B", "a/\u{301}b"),
    ("100%_*?[a]\"'\\", "100%_*?[a]\"'\\", "100%_*?[a]\"'\\"),
])
func aPathTextIsComparedLikeAPath(typed: String, text: String, canonicalText: String) throws {
    let pathText = try #require(PathText(typed))
    #expect(Array(pathText.text.utf8) == Array(text.utf8))
    #expect(Array(pathText.canonicalText.utf8) == Array(canonicalText.utf8))
}
