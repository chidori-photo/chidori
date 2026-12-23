// Covers features/labeling/keywords.feature.
import Testing
import ChidoriDomain

private func names(_ typed: String) throws -> [[String]] {
    try KeywordPath.list(in: typed).map { $0.names.map(\.text) }
}

@Test(arguments: [
    ("  New \t\n York  ", "New York"),
    ("New\u{A0}York", "New York"),
    ("Cafe\u{301}", "Café"),
    ("black|white / grey", "black|white / grey"),
    ("Rock & Roll: 100 % (live) #1", "Rock & Roll: 100 % (live) #1"),
])
func keywordNameKeepsItsSpellingWithoutSuperfluousSpaces(typed: String, text: String) throws {
    // Swift's `==` sees no difference between Unicode forms, but the bytes do.
    #expect(Array(try KeywordName(typed).text.utf8) == Array(text.utf8))
}

/// The accent makes the comma a part of another `Character`. The Greek question mark
/// U+037E is a semicolon in NFC.
@Test(arguments: [
    ("a,b", ","), ("a;b", ";"), ("a<b", "<"), ("a>b", ">"), ("a,\u{301}b", ","), ("a\u{37E}b", ";"), ("a\0b", "\0"),
])
func keywordNameRefusesSeparators(typed: String, found: String) {
    #expect(throws: KeywordTextError.forbiddenCharacter(found)) { try KeywordName(typed) }
}

@Test(arguments: ["", "  \t\n"])
func keywordNameIsNeverEmpty(typed: String) {
    #expect(throws: KeywordTextError.emptyName) { try KeywordName(typed) }
}

@Test func keywordNamesAreComparedWithoutCaseButWithAccents() throws {
    #expect(try KeywordName("ROME").canonicalText == KeywordName("rome").canonicalText)
    #expect(try KeywordName("CAFE\u{301}").canonicalText == KeywordName("café").canonicalText)
    #expect(try KeywordName("Cafe").canonicalText != KeywordName("Café").canonicalText)
}

@Test(arguments: [
    ("Rome", [["Rome"]]),
    ("Italy > Rome, Family", [["Italy", "Rome"], ["Family"]]),
    ("Italy>Lazio >  Rome;Family", [["Italy", "Lazio", "Rome"], ["Family"]]),
    (", Rome,, ;Family; ", [["Rome"], ["Family"]]),
    ("a\u{37E}b", [["a"], ["b"]]),
    ("a|b/c", [["a|b/c"]]),
    ("  ", []),
    ("", []),
])
func typedTextIsReadAsKeywords(typed: String, expected: [[String]]) throws {
    #expect(try names(typed) == expected)
}

@Test(arguments: ["Italy >", "> Rome", "Italy > > Rome", ">", "Family, Italy >"])
func aMissingNameNextToAnArrowIsRefused(typed: String) {
    #expect(throws: KeywordTextError.incompletePath) { try KeywordPath.list(in: typed) }
}

@Test func typedTextWithACharacterKeptForLaterIsRefused() {
    #expect(throws: KeywordTextError.forbiddenCharacter("<")) { try KeywordPath.list(in: "Rome, Italy < Europe") }
}
