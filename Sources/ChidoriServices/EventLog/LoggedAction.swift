import ChidoriDomain

/// What the user did with photos or keywords, in a form that can be in the file.
///
/// `UndoHistory.Action` can change with the menus. The names here can't.
public struct LoggedAction: Hashable, Sendable {
    public let action: UndoHistory.Action

    public init(_ action: UndoHistory.Action) { self.action = action }
}

extension LoggedAction: Codable {
    private enum CodingKeys: String, CodingKey { case name, label, rating, count }

    private enum Name: String, Codable {
        case setLabel = "set-label"
        case removeLabel = "remove-label"
        case rate
        case addKeywords = "add-keywords"
        case moveKeywords = "move-keywords"
        case removeKeyword = "remove-keyword"
        case renameKeyword = "rename-keyword"
        case deleteKeyword = "delete-keyword"
    }

    public func encode(to encoder: any Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        func write(_ name: Name) throws { try values.encode(name, forKey: .name) }
        switch action {
        case .setLabel(let label):
            try write(.setLabel)
            try values.encode(label.rawValue, forKey: .label)
        case .removeLabel: try write(.removeLabel)
        case .rate(let rating):
            try write(.rate)
            try values.encode(Self.number(of: rating), forKey: .rating)
        case .addKeywords(let count):
            try write(.addKeywords)
            try values.encode(count, forKey: .count)
        case .moveKeywords(let count):
            try write(.moveKeywords)
            try values.encode(count, forKey: .count)
        case .removeKeyword: try write(.removeKeyword)
        case .renameKeyword: try write(.renameKeyword)
        case .deleteKeyword: try write(.deleteKeyword)
        }
    }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        action = switch try values.decode(Name.self, forKey: .name) {
        case .setLabel: .setLabel(try Self.label(try values.decode(String.self, forKey: .label), in: decoder))
        case .removeLabel: .removeLabel
        case .rate: .rate(try Self.rating(try values.decode(Int.self, forKey: .rating), in: decoder))
        case .addKeywords: .addKeywords(count: try values.decode(Int.self, forKey: .count))
        case .moveKeywords: .moveKeywords(count: try values.decode(Int.self, forKey: .count))
        case .removeKeyword: .removeKeyword
        case .renameKeyword: .renameKeyword
        case .deleteKeyword: .deleteKeyword
        }
    }

    /// As in the catalog: -1 for rejected, 0 without a rating, or the number of stars.
    private static func number(of rating: Rating) -> Int {
        switch rating {
        case .rejected: -1
        case .unrated: 0
        case .stars(let stars): stars.rawValue
        }
    }

    private static func rating(_ number: Int, in decoder: any Decoder) throws -> Rating {
        switch number {
        case -1: return .rejected
        case 0: return .unrated
        default:
            guard let stars = Rating.Stars(rawValue: number) else { throw unknown("rating", in: decoder) }
            return .stars(stars)
        }
    }

    private static func label(_ name: String, in decoder: any Decoder) throws -> Label {
        guard let label = Label(rawValue: name) else { throw unknown("label", in: decoder) }
        return label
    }

    private static func unknown(_ what: String, in decoder: any Decoder) -> DecodingError {
        .dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Unknown \(what)"))
    }
}
