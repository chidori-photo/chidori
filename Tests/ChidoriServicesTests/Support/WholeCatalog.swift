import GRDB
import ChidoriDomain
import ChidoriServices
@testable import ChidoriPersistence

/// All items, folders and keywords of a small catalog, and what its smart collections find
/// there. This asks every rule about every item, as decision 0023 describes them: slow and simple,
/// so that a test can compare the queries with it.
struct WholeCatalog {
    let items: [Int64: MediaItem]
    let folders: [Int64: Folder]
    let keywords: [Int64: Keyword]
    /// The keywords that each item has itself, without empty sets.
    let itemKeywords: [Int64: Set<Int64>]

    init(_ catalog: CatalogDatabase) throws {
        let folders = try catalog.folders()
        self.folders = Dictionary(uniqueKeysWithValues: folders.map { ($0.id, $0) })
        items = Dictionary(uniqueKeysWithValues: try folders
            .flatMap { try catalog.mediaItems(inFolder: $0.id) }.map { ($0.id, $0) })
        keywords = Dictionary(uniqueKeysWithValues: try catalog.keywordTree().keywords.map { ($0.id, $0) })
        itemKeywords = try catalog.read { db in
            try Row.fetchAll(db, sql: "SELECT item_id, keyword_id FROM media_item_keywords")
                .reduce(into: [:]) { $0[$1["item_id"], default: []].insert($1["keyword_id"]) }
        }
    }

    /// What is in one of these collections.
    ///
    /// - Throws: `CatalogError.deletedTargets` for the first one that names something that is gone,
    ///   used ones first.
    func items(in id: Int64, of collections: [Int64: SmartCollection]) throws -> [MediaItem] {
        guard let collection = collections[id] else { throw CatalogError.smartCollectionNotFound(id) }
        let uses = CollectionUses(collections.mapValues(\.rules.usedCollectionIDs))
        for used in (uses.order(of: uses.needed(for: id)) ?? []).compactMap({ collections[$0] }) {
            let deleted = used.rules.targets.filter { target in
                switch target {
                case .keyword(let id): keywords[id] == nil
                case .folder(let id): folders[id] == nil
                case .collection: false
                }
            }
            guard deleted.isEmpty else { throw CatalogError.deletedTargets(deleted, of: used.reference) }
        }
        return items.values.filter { holds(collection.rules.root, for: $0, collections) }
    }

    /// The number of one of these collections, and what it follows from.
    func photoCount(in id: Int64, of collections: [Int64: SmartCollection]) throws -> CollectionPhotoCount {
        let items = try items(in: id, of: collections)
        let needed = CollectionUses(collections.mapValues(\.rules.usedCollectionIDs)).needed(for: id)
        let rules = collections.filter { needed.contains($0.key) }.mapValues(\.rules)
        let named = rules.values.flatMap(\.targets).compactMap { target -> Int64? in
            if case .keyword(let id) = target { id } else { nil }
        }
        return CollectionPhotoCount(
            photoCount: items.count { !$0.isMissing && $0.kind != .unsupported },
            basis: CollectionCountBasis(
                rules: rules, keywordIDs: Set(keywords.keys.filter { id in named.contains { isKeyword(id, in: $0) } })))
    }

    /// Whether a keyword is another one or somewhere inside it.
    func isKeyword(_ id: Int64, in other: Int64) -> Bool {
        isInside(id, other) { keywords[$0]?.parentID }
    }

    private func isInside(_ id: Int64, _ other: Int64, parent: (Int64) -> Int64?) -> Bool {
        var next: Int64? = id
        while let id = next {
            if id == other { return true }
            next = parent(id)
        }
        return false
    }

    private func holds(_ rule: CollectionRule, for item: MediaItem, _ collections: [Int64: SmartCollection]) -> Bool {
        let keywordIDs = itemKeywords[item.id] ?? []
        switch rule {
        case .all(let rules): return !rules.contains { !holds($0, for: item, collections) }
        case .any(let rules): return rules.contains { holds($0, for: item, collections) }
        case .not(let rule): return !holds(rule, for: item, collections)
        case .label(let label): return item.colorLabel == label
        case .rejected: return item.rating == .rejected
        case .stars(let least):
            guard case .stars(let stars) = item.rating else { return false }
            return stars >= least
        case .noKeyword: return keywordIDs.isEmpty
        case .numberOfKeywords(let condition):
            let count = keywordIDs.count
            return switch condition {
            case .exactly(let number): count == number.value
            case .lessThan(let number): count < number.value
            case .atMost(let number): count <= number.value
            case .atLeast(let number): count >= number.value
            case .moreThan(let number): count > number.value
            case .between(let numbers): count >= numbers.lowerBound.value && count <= numbers.upperBound.value
            }
        case .keyword(let id, includesNested: false): return keywordIDs.contains(id)
        case .keyword(let id, includesNested: true): return keywordIDs.contains { isKeyword($0, in: id) }
        case .captured(let range):
            guard let date = item.captureDate else { return false }
            return date >= range.from ?? .min && (range.before.map { date < $0 } ?? true)
        case .kind(let kind): return item.kind == kind
        case .folder(let id, includesSubfolders: false): return item.folderID == id
        case .folder(let id, includesSubfolders: true):
            return isInside(item.folderID, id) { folders[$0]?.parentID }
        case .pathContains(let text):
            // Bytes, because Swift compares strings by whole characters: for it, "/" isn't in
            // a slash that an accent follows. The path of the root folder is left out.
            let rootPath = folders.values.first(where: \.isRoot)?.path.canonicalKey ?? ""
            return Array(item.path.canonicalKey.utf8.dropFirst(rootPath.utf8.count))
                .contains(Array(text.canonicalText.utf8))
        case .collection(let id):
            return collections[id].map { holds($0.rules.root, for: item, collections) } ?? false
        }
    }
}
