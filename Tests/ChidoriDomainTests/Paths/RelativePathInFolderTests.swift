// The quick way to read a path whose folder is known gives what `RelativePath(_:)` gives (#1218).
import Testing
@testable import ChidoriDomain

/// What came out of reading a path, with code points, because `==` for strings calls two Unicode
/// forms of a name equal.
private enum Outcome: Equatable {
    case path(display: [Unicode.Scalar], key: [Unicode.Scalar], name: [Unicode.Scalar])
    case refused(PathError)

    init(_ read: () throws -> RelativePath) throws {
        do {
            let path = try read()
            self = .path(
                display: Array(path.displayPath.unicodeScalars), key: Array(path.canonicalKey.unicodeScalars),
                name: Array(path.lastComponent.unicodeScalars))
        } catch let error as PathError {
            self = .refused(error)
        }
    }
}

/// Makes up names and paths, also ones that no folder can have.
private struct MadeUpPaths {
    private static let pieces = [
        "a", "B", "Z", "7", " ", ".", "..", "\\", ":", "_", "Trip", "IMG", "\r\n", "\u{7F}",
        // Accents as one character, as a letter and a mark, and several marks in both orders.
        "é", "e\u{301}", "É", "E\u{301}", "ệ", "e\u{323}\u{302}", "e\u{302}\u{323}", "Å", "\u{212B}", "\u{301}", "\u{338}",
        // Letters whose lowercase form is longer, or depends on the language or the place.
        "ß", "ẞ", "İ", "I", "ı", "ﬁ", "Σ", "ς", "ŉ", "ǅ",
        "京都", "が", "か\u{3099}", "ｶﾞ", "한", "\u{1112}\u{1161}\u{11AB}", "Привет", "Й", "И\u{306}", "שָׁ", "عَ", "हि", "Ꭰ", "ꭰ",
        "😀", "👩\u{200D}👧", "🇮🇹", "𐐀",
        // Invisible ones.
        "\u{200B}", "\u{200D}", "\u{FEFF}", "\u{AD}", "\u{202E}", "\u{FE0F}", "\u{A0}",
    ]
    private var random = SplitMix64(seed: 1_218)

    mutating func number(below bound: Int) -> Int { Int(random.next(upperBound: UInt64(bound))) }

    mutating func chance(_ percent: Int) -> Bool { number(below: 100) < percent }

    private mutating func pick(_ texts: [String]) -> String { texts[number(below: texts.count)] }

    /// Mostly one name. Sometimes nothing, or something with a slash or NUL in it.
    mutating func name() -> String {
        if chance(4) { return pick(["", ".", "..", "\u{0}"]) }
        var name = ""
        for _ in 0...number(below: 5) { name += pick(Self.pieces) }
        if chance(5) { name += pick(["/", "//", "/\u{301}", "/.", "/../", "\u{0}", "/b"]) + (chance(50) ? pick(Self.pieces) : "") }
        return name
    }

    mutating func path() -> String {
        var path = name()
        for _ in 0..<number(below: 4) { path += (chance(3) ? "//" : "/") + name() }
        return path
    }
}

@Test func aPathInAKnownFolderIsReadAsWithoutIt() throws {
    var made = MadeUpPaths()
    var inside = 0
    var elsewhere = 0
    var refused = 0
    for _ in 0..<60_000 {
        guard let folder = try? RelativePath(made.path()) else { continue }
        let name = made.name()
        let raw: String
        switch made.number(below: 10) {
        // The folder in another spelling, or only the start of its name.
        case 0: raw = folder.canonicalKey + "/" + name
        case 1: raw = folder.displayPath + name
        case 2: raw = made.path()
        case 3: raw = folder.displayPath
        default: raw = folder.displayPath + "/" + name
        }
        let expected = try Outcome { try RelativePath(raw) }
        let quick = try Outcome { try RelativePath(raw, inside: folder) }
        #expect(quick == expected, "\(raw.debugDescription) in \(folder.displayPath.debugDescription)")
        switch expected {
        case .refused: refused += 1
        case .path(let display, _, let name):
            #expect(name == RelativePath.components(of: raw).last.map { Array($0.unicodeScalars) })
            if display == Array((folder.displayPath + "/").unicodeScalars) + name { inside += 1 } else { elsewhere += 1 }
        }
    }
    // Otherwise the test would compare too little of one kind.
    #expect(inside > 10_000 && elsewhere > 5_000 && refused > 1_000, "\(inside), \(elsewhere), \(refused)")
}
