import Foundation

/// Events as JSON, and back.
extension LoggedEvent {
    var kind: EventKind {
        switch self {
        case .opened: .opened
        case .notQuit: .notQuit
        case .quit: .quit
        case .entriesMissing: .entriesMissing
        case .labels: .labels
        case .ratings: .ratings
        case .keywords: .keywords
        case .folderLabels: .folderLabels
        case .collections: .collections
        case .undo: .undo
        case .redo: .redo
        case .indexJob: .indexJob
        case .backupToNAS: .backupNAS
        case .backupToICloud: .backupICloud
        }
    }

    func json() throws -> String {
        switch self {
        case .opened(let details): try Self.json(of: details)
        case .notQuit(let details): try Self.json(of: details)
        case .quit: "{}"
        case .entriesMissing(let details): try Self.json(of: details)
        case .labels(let details), .ratings(let details), .keywords(let details): try Self.json(of: details)
        case .folderLabels(let details): try Self.json(of: details)
        case .collections(let details): try Self.json(of: details)
        case .undo(let details), .redo(let details): try Self.json(of: details)
        case .indexJob(let details): try Self.json(of: details)
        case .backupToNAS(let details), .backupToICloud(let details): try Self.json(of: details)
        }
    }

    private static func json(of details: some EventDetails) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return String(decoding: try encoder.encode(details), as: UTF8.self)
    }
}

extension EventLogEntry.Contents {
    /// Never fails: what can't be understood is kept as it is.
    init(kind: String, json: String) {
        do {
            guard let known = EventKind(rawValue: kind) else {
                self = .unknown(kind: kind, json: json)
                return
            }
            self = switch known {
            case .opened: try Self.read(json, LoggedEvent.opened)
            case .notQuit: try Self.read(json, LoggedEvent.notQuit)
            case .quit: try Self.read(json) { (_: NoDetails) in .quit }
            case .entriesMissing: try Self.read(json, LoggedEvent.entriesMissing)
            case .labels: try Self.read(json, LoggedEvent.labels)
            case .ratings: try Self.read(json, LoggedEvent.ratings)
            case .keywords: try Self.read(json, LoggedEvent.keywords)
            case .folderLabels: try Self.read(json, LoggedEvent.folderLabels)
            case .collections: try Self.read(json, LoggedEvent.collections)
            case .undo: try Self.read(json, LoggedEvent.undo)
            case .redo: try Self.read(json, LoggedEvent.redo)
            case .indexJob: try Self.read(json, LoggedEvent.indexJob)
            case .backupNAS: try Self.read(json, LoggedEvent.backupToNAS)
            case .backupICloud: try Self.read(json, LoggedEvent.backupToICloud)
            }
        } catch {
            self = .unknown(kind: kind, json: json)
        }
    }

    private static func read<Details: EventDetails>(
        _ json: String, _ event: (Details) -> LoggedEvent
    ) throws -> Self {
        let data = Data(json.utf8)
        let read = try JSONDecoder().decode(WithUnknownNames<Details>.self, from: data)
        // Reading the text a second time is slower, but only entries of a newer version need it.
        let others = read.unknownNames.isEmpty ? [:] : try texts(of: read.unknownNames, in: data)
        return .known(event(read.details), others: others)
    }

    private static func texts(of names: [String], in data: Data) throws -> [String: String] {
        let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
        var texts: [String: String] = [:]
        for name in names {
            guard let value = object[name] else { continue }
            if let text = value as? String {
                texts[name] = text
            } else {
                texts[name] = String(decoding: try JSONSerialization.data(
                    withJSONObject: value, options: [.fragmentsAllowed, .sortedKeys, .withoutEscapingSlashes]), as: UTF8.self)
            }
        }
        return texts
    }
}

private struct NoDetails: EventDetails {
    /// An enum without cases can't be a list of names, so this one is never used.
    enum CodingKeys: String, CodingKey, CaseIterable { case none = "" }

    init(from decoder: any Decoder) throws {}
    func encode(to encoder: any Encoder) throws {}
}

/// The details of an event, and the names of those that this version doesn't know.
private struct WithUnknownNames<Details: EventDetails>: Decodable {
    let details: Details
    let unknownNames: [String]

    /// Takes any name.
    private struct AnyName: CodingKey {
        let stringValue: String
        var intValue: Int? { nil }
        init?(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { nil }
    }

    init(from decoder: any Decoder) throws {
        details = try Details(from: decoder)
        let known = Details.CodingKeys.allCases.map(\.stringValue)
        unknownNames = try decoder.container(keyedBy: AnyName.self).allKeys
            .map(\.stringValue).filter { !known.contains($0) }
    }
}
