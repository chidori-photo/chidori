import Foundation

/// JSON as it is, for the rules of a smart album: their values can be anything, and nothing in them
/// may be read as something else, such as `1` as true.
enum JSONValue: Decodable, Equatable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    /// Swift would write the same, but take two texts for one if only their accents are stored in another way.
    /// To LightCraft, they are two.
    static func == (one: Self, other: Self) -> Bool {
        switch (one, other) {
        case (.null, .null): true
        case (.bool(let one), .bool(let other)): one == other
        case (.number(let one), .number(let other)): one == other
        case (.string(let one), .string(let other)): one.utf8.elementsEqual(other.utf8)
        case (.array(let one), .array(let other)): one == other
        case (.object(let one), .object(let other)): one == other
        default: false
        }
    }

    init(from decoder: any Decoder) throws {
        let value = try decoder.singleValueContainer()
        if value.decodeNil() {
            self = .null
        } else if let bool = try? value.decode(Bool.self) {
            self = .bool(bool)
        } else if let number = try? value.decode(Double.self) {
            self = .number(number)
        } else if let string = try? value.decode(String.self) {
            self = .string(string)
        } else if let array = try? value.decode([JSONValue].self) {
            self = .array(array)
        } else {
            self = .object(try value.decode([String: JSONValue].self))
        }
    }

    subscript(name: String) -> JSONValue {
        if case .object(let members) = self { members[name] ?? .null } else { .null }
    }

    /// For the report.
    var text: String {
        switch self {
        case .null: "null"
        case .bool(let bool): "\(bool)"
        case .number(let number): Int64(exactly: number).map { "\($0)" } ?? "\(number)"
        case .string(let string): string
        case .array(let values): "[\(values.map(\.text).joined(separator: ", "))]"
        case .object(let members):
            "{\(members.sorted { $0.key < $1.key }.map { "\($0.key): \($0.value.text)" }.joined(separator: ", "))}"
        }
    }

    /// A number, or text that has nothing else in it. LightCraft also reads some that no editor writes,
    /// such as "f/2" and "inf".
    var plainNumber: Double? {
        switch self {
        case .number(let number): return number
        case .string(let string):
            let text = trimmedText(string)
            return text.wholeMatch(of: /-?[0-9]+(\.[0-9]+)?/) == nil ? nil : Double(text)
        case .null, .bool, .array, .object: return nil
        }
    }

    /// LightCraft allows a tiny difference for some comparisons and not for others (`num_op` in its `rules.rs`).
    /// That only matters for numbers that aren't whole, and no rule about a number of things needs one.
    var wholeNumber: Double? { plainNumber.flatMap { $0 == $0.rounded() ? $0 : nil } }

    /// The ID in a rule about an album, which LightCraft also reads from text.
    var albumID: UInt64? {
        switch self {
        // Above this, another ID could be read as this one.
        case .number(let number): return number < 9_007_199_254_740_992 ? UInt64(exactly: number) : nil
        case .string(let string):
            // `3.0` too, but nothing else that only Swift takes for a number.
            let text = trimmedText(string)
            guard text.wholeMatch(of: /[0-9]+(\.0+)?/) != nil, let number = Double(text) else { return nil }
            return JSONValue.number(number).albumID
        case .null, .bool, .array, .object: return nil
        }
    }
}

/// Without the spaces, tabs and line breaks around it, as Rust's `trim` does it.
func trimmedText(_ text: String) -> String { trimmedAsInLightCraft(text) ?? "" }

/// What a smart album shows: LightCraft's `Filter`, which has the rules in one of its members.
struct AlbumFilter {
    let members: [String: JSONValue]
    /// The albums that it names, also in rules that chidori doesn't have. LightCraft looks for loops
    /// in the same way.
    let usedAlbumIDs: Set<UInt64>

    init(_ json: Data) throws {
        members = try JSONDecoder().decode([String: JSONValue].self, from: json)
        func ids(in group: JSONValue) -> [UInt64] {
            guard case .array(let rules) = group["rules"] else { return [] }
            return rules.flatMap { rule in
                if case .object = rule["group"] { return ids(in: rule["group"]) }
                return rule["field"] == .string("album") ? [rule["value"].albumID].compactMap(\.self) : []
            }
        }
        var named = [members["album"] ?? .null]
        if case .array(let more) = members["albums"] { named += more }
        usedAlbumIDs = Set(ids(in: members["ruleSet"] ?? .null) + named.compactMap(\.albumID))
    }

    /// The members that restrict something.
    var restrictions: [String: JSONValue] { members.filter { $0.value != .null && $0.value != Self.defaults[$0.key] } }

    /// What the members have that don't restrict anything. All others are null then.
    static let defaults: [String: JSONValue] = [
        "text": .string(""), "rating": .number(0), "ratingOp": .string("atLeast"), "only": .array([]), "onlyNone": .bool(false),
        "labels": .array([]), "flags": .array([]), "deleted": .bool(false), "subfolders": .bool(false),
        // More of what the member without the "s" has: a photo needs only one of them all. So even an
        // `album` means something else beside `albums`.
        "albums": .array([]), "dates": .array([]), "keywords": .array([]), "libraryFolders": .array([]),
    ]
}

extension LightCraftLibrary {
    /// The filters of all smart albums. LightCraft takes one that is a folder too for a folder.
    func smartAlbumFilters() throws -> [UInt64: AlbumFilter] {
        try Dictionary(uniqueKeysWithValues: albums.compactMap { album in
            try album.isFolder ? nil : album.rules.map { (album.id, try AlbumFilter($0)) }
        })
    }
}
