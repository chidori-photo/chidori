// Covers the text in the path in features/collections/smart-collections.feature.
import Testing
import ChidoriDomain

/// "Path contains nothing" and "path contains a slash" would find the whole library.
@Test(arguments: ["", "/", "///", " ", "/ /", "\u{200B}", "/\u{200D}/"])
func aPathTextHasSomethingVisibleBesidesSlashes(typed: String) {
    #expect(PathText(typed) == nil)
}

/// They come along when text is pasted. Nobody would see why the rule finds nothing.
@Test(arguments: [
    "Winter\n", "\tWinter", "Win\u{0}ter", "\u{7F}Winter", "Winter\u{2028}", "\u{2029}Winter",
    "Winter\u{FEFF}", "\u{200E}Winter", "Win\u{200B}ter", "Win\u{AD}ter", "\u{202A}/Winter/\u{202C}",
])
func aPathTextHasNoInvisibleCharacters(typed: String) {
    #expect(PathText(typed) == nil)
}

/// Names of real files have these, and the catalog's paths keep them.
@Test(arguments: [
    // A family, a heart in color, "I want" in Persian, a variant of a Japanese character, and the flag of England.
    "👨\u{200D}👩\u{200D}👧", "❤\u{FE0F}", "می\u{200C}خواهم", "葛\u{E0100}",
    "🏴\u{E0067}\u{E0062}\u{E0065}\u{E006E}\u{E0067}\u{E007F}",
    // macOS puts a narrow space into the names of screenshots.
    "9.41\u{202F}am", "a\u{A0}b",
])
func aPathTextKeepsWhatFilenamesHave(typed: String) throws {
    let pathText = try #require(PathText(typed))
    #expect(Array(pathText.text.utf8) == Array(typed.utf8))
    #expect(Array(pathText.canonicalText.utf8) == Array(typed.utf8))
}

@Test func pathTextsWithTheSameCanonicalTextAreEqual() throws {
    let upper = try #require(PathText("/Winter/"))
    let lower = try #require(PathText("/winter/"))
    let decomposed = try #require(PathText("/Cafe\u{0301}/"))
    let composed = try #require(PathText("/Caf\u{00E9}/"))
    #expect(upper == lower)
    #expect(upper.hashValue == lower.hashValue)
    #expect(decomposed == composed)
    #expect(decomposed.hashValue == composed.hashValue)
    #expect(upper != (try #require(PathText("/Summer/"))))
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
