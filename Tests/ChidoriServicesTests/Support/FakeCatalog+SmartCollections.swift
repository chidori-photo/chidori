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
