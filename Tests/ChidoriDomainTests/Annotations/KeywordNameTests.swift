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
    ("a,b", ","), ("a;b", ";"), ("a<b", "<"), ("a>b", ">"), ("a,\u{301}b", ","), ("a\u{37E}b", ";"),
    // Something invisible doesn't hide it.
    ("a\u{200B},b", ","),
])
func keywordNameRefusesSeparators(typed: String, found: String) {
    #expect(throws: KeywordTextError.forbiddenCharacter(found)) { try KeywordName(typed) }
}

/// Text from the web brings these along, and nobody can see them.
@Test(arguments: [
    "Ro\0me", "Rome\u{7}", "Ro\u{1F}me", "Ro\u{7F}me", "Rome\u{200B}", "\u{FEFF}Rome", "Ro\u{AD}me",
    "\u{202E}Rome\u{202C}", "\u{2068}Rome\u{2069}", "Ro\u{2060}me", "Ro\u{34F}me", "\u{E0001}Rome",
    // The spaces around it become one, or none at the end.
    "Rome \u{200B} ", "Rome \u{200D}",
])
func invisibleCharactersAreRemoved(typed: String) throws {
    let name = try KeywordName(typed)
    #expect(Array(name.text.utf8) == Array("Rome".utf8))
    #expect(try name == KeywordName("Rome"))
    #expect(try KeywordName("New \u{200B} York").text == "New York")
    // The accent joins its letter once nothing stands between them.
    #expect(Array(try KeywordName("Cafe\u{200B}\u{301}").text.utf8) == Array("Café".utf8))
}

/// Emoji and some scripts look different without them.
@Test(arguments: [
    // A family, a heart in color, "I want" in Persian, "Sri" in Sinhala, and a variant of a Japanese character.
    "👨\u{200D}👩\u{200D}👧", "❤\u{FE0F}", "می\u{200C}خواهم", "ශ\u{DCA}\u{200D}රී", "葛\u{E0100}",
])
func joinersAreKeptButNotCompared(typed: String) throws {
    let name = try KeywordName(typed)
    #expect(Array(name.text.utf8) == Array(typed.utf8))
    let plain = String(String.UnicodeScalarView(typed.unicodeScalars.filter {
        $0 != "\u{200C}" && $0 != "\u{200D}" && !$0.properties.isVariationSelector
    }))
    #expect(Array(name.canonicalText.utf8) == Array(try KeywordName(plain).canonicalText.utf8))
    #expect(Array(name.canonicalText.utf8) == Array(plain.utf8))
}

/// Only the tag characters tell these flags apart.
@Test func theFlagsOfEnglandAndScotlandAreTwoNames() throws {
    let england = "🏴\u{E0067}\u{E0062}\u{E0065}\u{E006E}\u{E0067}\u{E007F}"
    let scotland = "🏴\u{E0067}\u{E0062}\u{E0073}\u{E0063}\u{E0074}\u{E007F}"
    #expect(Array(try KeywordName(england).text.utf8) == Array(england.utf8))
    #expect(try KeywordName(england).canonicalText != KeywordName(scotland).canonicalText)
}

/// The catalog reads a name as if it was typed, and refuses the whole tree if one
/// comes out differently. It also refuses to store an empty name.
@Test func aNameReadAgainIsTheSame() {
    let scalars: [Unicode.Scalar] = [
        "R", "ß", "İ", "e", "\u{301}", "\u{345}", "\u{323}", "가", "\u{1100}", "\u{1161}", "ﬁ", "👩", "🏴",
        " ", "\t", "\u{A0}", "\u{2028}", "\u{85}", "\0", "\u{7}", "\u{200B}", "\u{34F}", "\u{115F}", "\u{180E}",
        "\u{200C}", "\u{200D}", "\u{FE0F}", "\u{180B}", "\u{E0100}", "\u{E0067}", "\u{E007F}",
    ]
    var random = SplitMix64(seed: 1)
    var valid = 0
    for _ in 0..<20_000 {
        let count = Int.random(in: 1...6, using: &random)
        let typed = String(String.UnicodeScalarView((0..<count).map { _ in scalars.randomElement(using: &random)! }))
        guard let name = try? KeywordName(typed) else { continue }
        valid += 1
        let again = try? KeywordName(name.text)
        let isSame = again.map {
            $0.text.utf8.elementsEqual(name.text.utf8) && $0.canonicalText.utf8.elementsEqual(name.canonicalText.utf8)
        }
        // SQLite's `length` stops at a NUL.
        guard isSame == true, name.canonicalText.unicodeScalars.first.map({ $0 != "\0" }) == true,
              !name.canonicalText.contains("  "), !name.canonicalText.hasSuffix(" ") else {
            Issue.record("\(typed.unicodeScalars.map { String($0.value, radix: 16) })")
            return
        }
    }
    #expect(valid > 10_000)
}

@Test(arguments: ["", "  \t\n", "\0", "\u{200B}", " \u{FEFF} \u{7}", "\u{200D}", "\u{FE0F} \u{200C}", "\u{E0067}\u{E007F}"])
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
    ("Rome, \u{200B}, \u{200D};Fam\u{AD}ily", [["Rome"], ["Family"]]),
    ("\u{FEFF}", []),
    ("  ", []),
    ("", []),
])
func typedTextIsReadAsKeywords(typed: String, expected: [[String]]) throws {
    #expect(try names(typed) == expected)
}

@Test(arguments: ["Italy >", "> Rome", "Italy > > Rome", ">", "Family, Italy >", "Italy > \u{200B}"])
func aMissingNameNextToAnArrowIsRefused(typed: String) {
    #expect(throws: KeywordTextError.incompletePath) { try KeywordPath.list(in: typed) }
}

@Test func typedTextWithACharacterKeptForLaterIsRefused() {
    #expect(throws: KeywordTextError.forbiddenCharacter("<")) { try KeywordPath.list(in: "Rome, Italy < Europe") }
}
