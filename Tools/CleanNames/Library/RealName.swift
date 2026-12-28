import ChidoriDomain
import Foundation
import LightCraftTakeover

/// A name or path as the NAS has it: bytes, which don't have to be text.
///
/// It isn't a `String`, because Swift calls two strings equal that only differ in how they store an accent. On the
/// NAS, those are two files.
struct RealName: Hashable, Sendable, Codable {
    let bytes: [UInt8]

    init(bytes: [UInt8]) { self.bytes = bytes }
    init(_ text: String) { bytes = Array(text.utf8) }

    private struct Hex: Codable { let hex: String }

    /// Text, or `{"hex": "…"}` if it is none.
    init(from decoder: any Decoder) throws {
        let value = try decoder.singleValueContainer()
        if let text = try? value.decode(String.self) {
            self.init(text)
            return
        }
        let digits = Array(try value.decode(Hex.self).hex.utf8)
        let bytes = stride(from: 0, to: digits.count, by: 2).map {
            UInt8(String(decoding: digits[$0..<min($0 + 2, digits.count)], as: UTF8.self), radix: 16)
        }
        guard digits.count % 2 == 0, !bytes.contains(nil) else {
            throw DecodingError.dataCorruptedError(in: value, debugDescription: "not a name")
        }
        self.init(bytes: bytes.compactMap(\.self))
    }

    func encode(to encoder: any Encoder) throws {
        var value = encoder.singleValueContainer()
        if let text { try value.encode(text) } else { try value.encode(Hex(hex: bytes.map { String(format: "%02x", $0) }.joined())) }
    }

    /// Nil if the bytes are no text.
    var text: String? { String(validating: bytes, as: UTF8.self) }
    /// To read, not to use.
    var shown: String { visible(String(decoding: bytes, as: UTF8.self)) }

    /// Of an entry in this folder. The path of the root folder is empty.
    func appending(_ name: RealName) -> RealName { bytes.isEmpty ? name : RealName(bytes: bytes + [UInt8(ascii: "/")] + name.bytes) }

    /// The folder that this path is in, and the name in it. Nil for the root folder.
    var parentAndName: (parent: RealName, name: RealName)? {
        guard !bytes.isEmpty else { return nil }
        guard let slash = bytes.lastIndex(of: UInt8(ascii: "/")) else { return (RealName(bytes: []), self) }
        return (RealName(bytes: Array(bytes[..<slash])), RealName(bytes: Array(bytes[(slash + 1)...])))
    }
}

/// Characters that a name on the share can't have. The share shows another one instead: one that has no meaning
/// of its own (U+F001 to U+F0FF), or a made-up short name such as `ABCDE~1.JPG`.
enum ShareNames {
    private static let placeholder: Unicode.Scalar = "\u{F000}"

    static func isSpecial(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar {
        case "\"", "*", ":", "<", ">", "?", "\\", "|", "\u{1}"..."\u{1F}", "\u{F000}"..."\u{F0FF}": true
        default: false
        }
    }

    static func specials(in name: String) -> [Unicode.Scalar] { name.unicodeScalars.filter(isSpecial) }

    /// Equal for a name on the NAS and the name that the share shows for it, unless that is a made-up short one.
    /// Different names can have the same key, so it is never enough alone.
    static func key(_ name: String) -> String {
        guard name.unicodeScalars.contains(where: isSpecial) else { return CanonicalText.folded(name) }
        return CanonicalText.folded(String(String.UnicodeScalarView(name.unicodeScalars.map { isSpecial($0) ? placeholder : $0 })))
    }

    /// Whether the share may show a made-up name for this one, whatever it does with special characters: with a space at
    /// the start or end, a dot at the end, or the name of a device of Windows, such as `con.jpg`.
    ///
    /// `clean_names.py` and `check.py` have the same rule. The tests of all three use the examples in `shown-names.json`.
    static func hasMadeUpName(_ name: String) -> Bool {
        // Scalars, because an accent after a dot would make one `Character` of both.
        let scalars = name.unicodeScalars
        guard let first = scalars.first, let last = scalars.last else { return true }
        func isSpace(_ scalar: Unicode.Scalar) -> Bool { scalar <= " " || scalar.properties.isWhitespace }
        let device = String(scalars.prefix { $0 != "." }).lowercased()
        return isSpace(first) || isSpace(last) || last == "." || scalars.contains("\u{7F}")
            || device.wholeMatch(of: /con|prn|aux|nul|(com|lpt)[0-9]/) != nil
    }

    /// Whether the share can have made it up. It says nothing about the real name then.
    static func isMadeUp(_ name: String) -> Bool { name.contains("~") }
}
