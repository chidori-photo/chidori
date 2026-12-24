import ChidoriDomain
import ChidoriServices

extension FakeCatalog: SmartCollectionCatalog {
    func smartCollections() throws -> [CollectionReference] {
        storedSmartCollections.values.map(\.reference).sorted { $0.id < $1.id }
    }

    func smartCollection(id: Int64) throws -> SmartCollection {
        guard let collection = storedSmartCollections[id] else { throw CatalogError.smartCollectionNotFound(id) }
        return collection
    }

    func createSmartCollection(named name: CollectionName, rules: RuleTree) throws -> SmartCollection {
        try requireTargets(of: rules)
        let collection = SmartCollection(id: nextSmartCollectionID, name: name, rules: rules)
        nextSmartCollectionID += 1
        storedSmartCollections[collection.id] = collection
        return collection
    }

    func renameSmartCollection(_ id: Int64, to name: CollectionName) throws {
        storedSmartCollections[id] = SmartCollection(id: id, name: name, rules: try smartCollection(id: id).rules)
    }

    func setRules(_ rules: RuleTree, ofSmartCollection id: Int64) throws {
        let name = try smartCollection(id: id).name
        try requireTargets(of: rules)
        let uses = CollectionUses(storedSmartCollections.mapValues(\.rules.usedCollectionIDs))
        if let loop = uses.loop(from: id, using: rules.usedCollectionIDs) {
            throw CatalogError.smartCollectionLoop(try loop.map { try smartCollection(id: $0).reference })
        }
        storedSmartCollections[id] = SmartCollection(id: id, name: name, rules: rules)
    }

    func deleteSmartCollection(_ id: Int64) throws {
        _ = try smartCollection(id: id)
        let users = storedSmartCollections.values.filter { $0.rules.usedCollectionIDs.contains(id) }
        guard users.isEmpty else {
            throw CatalogError.smartCollectionInUse(by: users.map(\.reference).sorted { $0.id < $1.id })
        }
        storedSmartCollections[id] = nil
    }

    func itemIDs(inSmartCollection id: Int64) async throws -> [Int64] {
        let collection = try smartCollection(id: id)
        // Used ones first, as the real catalog reports what is gone.
        let uses = CollectionUses(storedSmartCollections.mapValues(\.rules.usedCollectionIDs))
        for id in uses.order(of: uses.needed(for: id)) ?? [] {
            let used = try smartCollection(id: id)
            let deleted = used.rules.targets.filter { target in
                switch target {
                case .keyword(let id): storedKeywords[id] == nil
                case .folder(let id): storedFolders[id] == nil
                case .collection: false
                }
            }
            guard deleted.isEmpty else { throw CatalogError.deletedTargets(deleted, of: used.reference) }
        }
        return storedMediaItems.values.filter { holds(collection.rules.root, for: $0) }.map(\.id)
    }

    /// Slow and simple: asks every rule about one item, as decision 0023 describes them.
    private func holds(_ rule: CollectionRule, for item: MediaItem) -> Bool {
        let keywordIDs = itemKeywords[item.id] ?? []
        switch rule {
        case .all(let rules): return !rules.contains { !holds($0, for: item) }
        case .any(let rules): return rules.contains { holds($0, for: item) }
        case .not(let rule): return !holds(rule, for: item)
        case .label(let label): return item.colorLabel == label
        case .noKeyword: return keywordIDs.isEmpty
        case .keyword(let id, includesNested: false): return keywordIDs.contains(id)
        case .keyword(let id, includesNested: true):
            return keywordIDs.contains { isInside($0, id) { storedKeywords[$0]?.parentID } }
        case .captured(let range):
            guard let date = item.captureDate else { return false }
            return date >= range.from ?? .min && (range.before.map { date < $0 } ?? true)
        case .kind(let kind): return item.kind == kind
        case .folder(let id, includesSubfolders: false): return item.folderID == id
        case .folder(let id, includesSubfolders: true):
            return isInside(item.folderID, id) { storedFolders[$0]?.parentID }
        case .collection(let id):
            return storedSmartCollections[id].map { holds($0.rules.root, for: item) } ?? false
        }
    }

    /// Whether `id` is `other` or somewhere inside it.
    private func isInside(_ id: Int64, _ other: Int64, parent: (Int64) -> Int64?) -> Bool {
        var next: Int64? = id
        while let id = next {
            if id == other { return true }
            next = parent(id)
        }
        return false
    }

    private func requireTargets(of rules: RuleTree) throws {
        for target in rules.targets {
            switch target {
            case .keyword(let id):
                guard storedKeywords[id] != nil else { throw CatalogError.keywordNotFound(id) }
            case .folder(let id):
                guard storedFolders[id] != nil else { throw CatalogError.folderNotFound(id) }
            case .collection(let id): _ = try smartCollection(id: id)
            }
        }
    }
}
