// Covers features/labeling/own-label-names.feature.
import Testing
@testable import ChidoriDomain

private func names(_ given: (Label, String)...) throws -> LabelNames {
    try given.reduce(LabelNames()) { names, given in try names.naming(given.0, LabelName(given.1)) }
}

@Test func anyShortTextCanBeTheNameOfALabel() throws {
    for text in ["Für Oma & Opa: 10 × 15, matt 🖼️", "1", "?", "印刷", "a > b; c", "No labels", "Ｔｏ ｐｒｉｎｔ"] {
        #expect(try LabelName(text)?.text == text)
        #expect(try names((.blue, text))[.blue]?.text == text)
    }
    // Typed or pasted with spaces and invisible characters around it.
    #expect(try LabelName(" \u{200B}To \n print\t")?.text == "To print")
    for nothing in ["", "  ", "\u{200B}\n"] {
        #expect(try LabelName(nothing) == nil)
    }
}

@Test func aLabelNameHasAtMost50Characters() throws {
    #expect(try LabelName(String(repeating: "x", count: 50))?.text.count == 50)
    #expect(throws: CatalogError.labelNameTooLong) { try LabelName(String(repeating: "x", count: 51)) }
    // One visible character, but no short text.
    #expect(throws: CatalogError.labelNameTooLong) { try LabelName("e" + String(repeating: "\u{0301}", count: 60)) }
}

@Test func noTwoLabelsAreCalledTheSame() throws {
    let done = try names((.green, "Done"))
    // Also in letters that only look different: full-width and mathematical ones.
    for typed in ["Done", " DONE ", "do\u{200B}ne", "Ｄｏｎｅ", "𝐃𝐨𝐧𝐞", "𝒟one"] {
        #expect(throws: CatalogError.labelNameTaken(by: .green)) { try done.naming(.blue, LabelName(typed)) }
    }
    // The words for the colors, also that of a label that has a name of its own now.
    for color in Label.allCases where color != .blue {
        #expect(throws: CatalogError.labelNameTaken(by: color)) {
            try done.naming(.blue, LabelName(color.rawValue.uppercased()))
        }
    }
    #expect(throws: CatalogError.labelNameTaken(by: .red)) { try done.naming(.blue, LabelName("Ｒｅｄ")) }
    #expect(throws: CatalogError.labelNameTaken(by: .red)) { try done.naming(.blue, LabelName("𝐑𝐄𝐃")) }
    // A Cyrillic letter that looks the same is another one.
    #expect(try done.naming(.blue, LabelName("D\u{043E}ne"))[.blue]?.text == "D\u{043E}ne")
    // Another spelling of its own name, and one that is free again.
    #expect(try done.naming(.green, LabelName("DONE"))[.green]?.text == "DONE")
    #expect(try done.naming(.green, nil).naming(.blue, LabelName("Done"))[.blue]?.text == "Done")
}

/// The choice without a label is called that.
@Test func noLabelIsCalledNoLabel() throws {
    let done = try names((.green, "Done"))
    for typed in ["No label", " NO  LABEL ", "Ｎｏ ｌａｂｅｌ"] {
        for label in Label.allCases {
            #expect(throws: CatalogError.labelNameMeansNone) { try done.naming(label, LabelName(typed)) }
        }
    }
}

@Test func aLabelWithoutANameOfItsOwnIsCalledByItsColor() throws {
    let named = try names((.blue, "To print"), (.red, "Done"))
    #expect(named[.green] == nil)
    // Its own color is what it is called anyway.
    for name in [nil, try LabelName("Blue"), try LabelName("BLUE")] {
        #expect(try named.naming(.blue, name) == names((.red, "Done")))
    }
}

/// `KeywordName` keeps the characters that some flags are made of.
@Test(arguments: ["Done\u{E0020}", "Green\u{E0067}", "No label\u{E0020}"])
func aLabelNameDoesNotDifferByWhatNobodySees(typed: String) throws {
    let names = try LabelNames().naming(.red, LabelName("Done"))
    #expect(throws: CatalogError.self) { try names.naming(.blue, LabelName(typed)) }
}
