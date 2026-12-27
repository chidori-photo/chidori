// Covers no feature file: the takeover from LightCraft isn't part of the app (#470).
import Foundation
import Testing
@testable import LightCraftTakeover

/// Reads text from memory that ends right behind it.
private func read<Value>(_ json: String, _ body: (inout JSONReader) throws -> Value) throws -> Value {
    try Array(json.utf8).withUnsafeBytes { bytes in
        var reader = JSONReader(bytes, in: 0..<bytes.count, file: "test")
        let value = try body(&reader)
        try reader.finish()
        return value
    }
}

@Test(arguments: [
    #""""#, #""plain""#, #""caf\u00e9 \ud83d\udc36""#, #""a \"b\" \\""#, #""\\""#, #""\\\"""#, #"" \/ \n \t ""#, #""é 🐶""#,
])
func stringsAreReadAsByFoundation(json: String) throws {
    let expected = try JSONDecoder().decode(String.self, from: Data(json.utf8))
    let found = try read(json) { try $0.string() }
    #expect(Array(found.utf8) == Array(expected.utf8))
}

@Test(arguments: [
    // Strings that don't end, and brackets that don't fit.
    #"""#, #""abc"#, #""abc\""#, #""\\\""#, "[", "{", "[}", "{]", "[[]", "]", "[1,2}", "", " ", ",", "[1]]", #"{"a":1"#,
    // Commas and colons that are missing, too many or in a wrong place.
    "[1 2]", "[1,]", "[,1]", "[1,,2]", "[1:2]", "[[1][2]]", "[{}{}]", #"["a""b"]"#, #"{"a" 1}"#, #"{"a"}"#, #"{"a":}"#, "{1:2}", "{:1}",
    #"{"a":1 "b":2}"#, #"{"a":1,}"#, #"{,"a":1}"#, #"{"a":1:2}"#, #"{"a","b"}"#, #"{"a":[1,2] "b":3}"#, #"{"a" "b" 1 2 [3 4]}"#, ",1", "1,",
])
func brokenJSONIsNotSkipped(json: String) {
    #expect(throws: LibraryRefusal.self) { try read(json) { try $0.skipValue() } }
}

@Test func aValueIsSkippedAsAWhole() throws {
    let json = #" { "a" : [ 1.5e-3 , { "b" : "}]\"" } , null ] , "c" : 7 } "#
    let number: UInt8? = try read(json) { reader in
        var number: UInt8?
        try reader.members { reader, key in
            switch key {
            case "a": try reader.skipValue()
            case "c": number = try reader.integer()
            default: throw reader.unreadable
            }
        }
        return number
    }
    #expect(number == 7)
}

/// The rules of a smart album are handed on, so nothing in them can be wrong.
@Test func jsonThatIsHandedOnIsValid() throws {
    let json = #"{"a":[1.5e-3,null,"\u00e9"]}"#
    #expect(try read(" " + json) { try $0.data() } == Data(json.utf8))
    for json in ["nul", "[tru]", "[1.5.3]", #"{"a":"\x"}"#, #""\ud83d""#] {
        #expect(throws: LibraryRefusal.self, "\(json)") { try read(json) { try $0.data() } }
    }
}

/// JSON only has them escaped. The text around them differs in length, because eight bytes are
/// looked at together.
@Test(arguments: 0..<20)
func controlCharactersInStringsAreRefused(place: Int) throws {
    for byte in 0..<0x20 as Range<UInt8> {
        for (before, after) in [("", ""), ("", "abcdefghijkl"), ("\\", "abcdefghijkl")] {
            let json = "\"" + String(repeating: "é", count: place / 2) + String(repeating: "a", count: place % 2)
                + before + String(UnicodeScalar(byte)) + after + "\""
            #expect(throws: LibraryRefusal.self, "\(byte)") { try read(json) { try $0.skipValue() } }
            #expect(throws: LibraryRefusal.self, "\(byte)") { try read(json) { try $0.string() } }
        }
    }
    // Those next to them are allowed.
    let json = "\"" + String(repeating: "a", count: place) + " !#[]\u{7F}\u{80}\u{100}\""
    #expect(try read(json) { try $0.string() } == String(json.dropFirst().dropLast()))
}

/// The memory for the depth is limited.
@Test func aValueCanBe127LevelsDeep() throws {
    func nested(_ depth: Int) -> String { String(repeating: "[{\"a\":", count: depth / 2) + "[]" + String(repeating: "}]", count: depth / 2) }
    try read(nested(126)) { try $0.skipValue() }
    #expect(throws: LibraryRefusal.self) { try read(nested(128)) { try $0.skipValue() } }
}

@Test func numbersThatDoNotFitAreRefused() throws {
    #expect(try read("255") { try $0.integer() as UInt8 } == 255)
    #expect(try read("18446744073709551615") { try $0.integer() as UInt64 } == .max)
    #expect(try read("0") { try $0.integer() as UInt8 } == 0)
    // Also without a look at what follows, as when a number is read from its known place.
    for json in ["256", "300", "-1", "1.5", "1e3", "1E3", "1-", "1abc", "01", "00", "", "null", "\"1\""] {
        #expect(throws: LibraryRefusal.self, "\(json)") {
            try Array(json.utf8).withUnsafeBytes { bytes in
                var reader = JSONReader(bytes, in: 0..<bytes.count, file: "test")
                _ = try reader.integer() as UInt8
            }
        }
    }
    for json in ["tru", "truee", "falsee", "nul", "1"] {
        #expect(throws: LibraryRefusal.self, "\(json)") { try read(json) { try $0.null() ? true : $0.bool() } }
    }
}
