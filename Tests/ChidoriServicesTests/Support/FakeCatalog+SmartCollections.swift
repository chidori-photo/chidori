import ChidoriDomain
import ChidoriServices
@testable import ChidoriPersistence

extension FakeCatalog: SmartCollectionCatalog {
    func smartCollections() throws -> [CollectionReference] {
        storedSmartCollections.values.map(\.reference).sorted { $0.id < $1.id }
    }

    func smartCollection(id: Int64) throws -> SmartCollection {
        guard let collection = storedSmartCollections[id] else { throw CatalogError.smartCollectionNotFound(id) }
        return collection
    }

    func collectionUses() throws -> CollectionUses {
        CollectionUses(storedSmartCollections.mapValues(\.rules.usedCollectionIDs).filter { !$0.value.isEmpty })
    }

    func createSmartCollection(
        named name: CollectionName, rules: RuleTree, inFolder folderID: Int64?
    ) throws -> SmartCollection {
        try requireTargets(of: rules)
        try collectionTree().checkNew(name, inFolder: folderID)
        let collection = SmartCollection(id: nextSmartCollectionID, folderID: folderID, name: name, rules: rules)
        nextSmartCollectionID += 1
        storedSmartCollections[collection.id] = collection
        return collection
    }

    func moveSmartCollection(_ id: Int64, toFolder folderID: Int64?) throws {
        let collection = try smartCollection(id: id)
        try collectionTree().checkMove(of: .collection(collection.reference), toFolder: folderID)
        storedSmartCollections[id] = SmartCollection(
            id: id, folderID: folderID, name: collection.name, rules: collection.rules)
    }

    func createCollectionFolder(named name: CollectionName, inFolder parentID: Int64?) throws -> CollectionFolder {
        try collectionTree().checkNew(name, inFolder: parentID)
        let folder = CollectionFolder(id: nextCollectionFolderID, parentID: parentID, name: name)
        nextCollectionFolderID += 1
        storedCollectionFolders[folder.id] = folder
        return folder
    }

    func renameCollectionFolder(_ id: Int64, to name: CollectionName) throws {
        let tree = try collectionTree()
        let folder = try tree.folder(id: id)
        try tree.checkRename(of: .folder(folder), to: name)
        storedCollectionFolders[id] = CollectionFolder(id: id, parentID: folder.parentID, name: name)
    }

    func moveCollectionFolder(_ id: Int64, toFolder parentID: Int64?) throws {
        let tree = try collectionTree()
        let folder = try tree.folder(id: id)
        try tree.checkMove(of: .folder(folder), toFolder: parentID)
        storedCollectionFolders[id] = CollectionFolder(id: id, parentID: parentID, name: folder.name)
    }

    func deleteCollectionFolder(_ id: Int64, expecting contents: CollectionFolderContents) throws {
        let uses = CollectionUses(storedSmartCollections.mapValues(\.rules.usedCollectionIDs))
        let order = try collectionTree().deletionOrder(of: id, expecting: contents, uses: uses)
        for id in order.collectionIDs { storedSmartCollections[id] = nil }
        for id in order.folderIDs { storedCollectionFolders[id] = nil }
    }

    func collectionTree() throws -> CollectionTree {
        let folders = storedCollectionFolders.values.sorted { $0.id < $1.id }
        let collections = try smartCollections()
        var comparedNames: [CollectionEntry: String] = [:]
        for folder in folders {
            comparedNames[.folder(folder)] = folder.name?.canonicalText ?? unreadableFolderNames[folder.id]
        }
        for collection in collections { comparedNames[.collection(collection)] = collection.name?.canonicalText }
        return try CollectionTree(folders: folders, collections: collections, comparedNames: comparedNames)
    }

    func renameSmartCollection(_ id: Int64, to name: CollectionName) throws {
        let collection = try smartCollection(id: id)
        try collectionTree().checkRename(of: .collection(collection.reference), to: name)
        storedSmartCollections[id] = SmartCollection(
            id: id, folderID: collection.folderID, name: name, rules: collection.rules)
    }

    func setRules(_ rules: RuleTree, ofSmartCollection id: Int64) throws {
        let collection = try smartCollection(id: id)
        try requireTargets(of: rules)
        let uses = CollectionUses(storedSmartCollections.mapValues(\.rules.usedCollectionIDs))
        if let loop = uses.loop(from: id, using: rules.usedCollectionIDs) {
            throw CatalogError.smartCollectionLoop(try loop.map { try smartCollection(id: $0).reference })
        }
        storedSmartCollections[id] = SmartCollection(
            id: id, folderID: collection.folderID, name: collection.name, rules: rules)
    }

    func changeSmartCollection(
        _ id: Int64, to name: CollectionName, movingTo destination: CollectionDestination?, rules: RuleTree
    ) throws -> SmartCollection {
        let before = try smartCollection(id: id)
        let folderID = destination.map(\.folderID) ?? before.folderID
        try collectionTree().checkChange(of: .collection(before.reference), to: name, inFolder: folderID)
        storedSmartCollections[id] = SmartCollection(id: id, folderID: folderID, name: name, rules: before.rules)
        do {
            try setRules(rules, ofSmartCollection: id)
        } catch {
            storedSmartCollections[id] = before
            throw error
        }
        return try smartCollection(id: id)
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
        try items(inSmartCollection: id).map(\.id)
    }

    func matchCount(of rules: RuleTree, editing id: Int64?) async throws -> RuleMatchCount {
        try requireTargets(of: rules)
        let uses = CollectionUses(storedSmartCollections.mapValues(\.rules.usedCollectionIDs))
        if let id, let loop = uses.loop(from: id, using: rules.usedCollectionIDs) {
            throw CatalogError.smartCollectionLoop(try loop.map { try smartCollection(id: $0).reference })
        }
        // As if they were saved, under an ID that no other has.
        let id = nextSmartCollectionID
        storedSmartCollections[id] = SmartCollection(id: id, folderID: nil, name: try CollectionName("Edited"), rules: rules)
        defer { storedSmartCollections[id] = nil }
        do {
            let items = try items(inSmartCollection: id)
            return RuleMatchCount(total: items.count, unsupportedCount: items.count { $0.kind == .unsupported })
        } catch CatalogError.smartCollectionTooLarge {
            throw CatalogError.smartCollectionTooLarge(nil)
        }
    }

    func items(inSmartCollection id: Int64) throws -> [MediaItem] {
        let collection = try smartCollection(id: id)
        let uses = CollectionUses(storedSmartCollections.mapValues(\.rules.usedCollectionIDs))
        let needed = uses.needed(for: id)
        // Used ones first, as the real catalog reports what is gone.
        let ordered = try (uses.order(of: needed) ?? []).map { try smartCollection(id: $0) }
        guard needed.count <= CatalogDatabase.maxNeededCollections,
              ordered.reduce(0, { $0 + $1.rules.ruleCount }) <= CatalogDatabase.maxNeededRules
        else { throw CatalogError.smartCollectionTooLarge(collection.reference) }
        for used in ordered {
            let deleted = used.rules.targets.filter { target in
                switch target {
                case .keyword(let id): storedKeywords[id] == nil
                case .folder(let id): storedFolders[id] == nil
                case .collection: false
                }
            }
            guard deleted.isEmpty else { throw CatalogError.deletedTargets(deleted, of: used.reference) }
        }
        guard layerCount(of: ordered) <= CatalogDatabase.maxLayers else {
            throw CatalogError.smartCollectionTooLarge(collection.reference)
        }
        return storedMediaItems.values.filter { holds(collection.rules.root, for: $0) }
    }

    /// How many shared collections are in a row, each used by the next one: directly, or
    /// through others that are used only once. The real catalog also makes a layer where
    /// rules are too deep inside each other for SQLite. That takes dozens of collections in
    /// a row, and is left out here.
    ///
    /// - Parameter ordered: Each one after those that it uses.
    private func layerCount(of ordered: [SmartCollection]) -> Int {
        let uses = ordered.map { ($0.id, namedCollections($0.rules.root)) }
        let useCounts = Dictionary(uses.flatMap(\.1).map { ($0, 1) }, uniquingKeysWith: +)
        var layers: [Int64: Int] = [:]
        for (id, used) in uses {
            layers[id] = (used.compactMap { layers[$0] }.max() ?? 0) + (useCounts[id, default: 0] > 1 ? 1 : 0)
        }
        return layers.values.max() ?? 0
    }

    /// The collections that a rule names, each as often as it does.
    private func namedCollections(_ rule: CollectionRule) -> [Int64] {
        switch rule {
        case .all(let rules), .any(let rules): rules.flatMap(namedCollections)
        case .not(let rule): namedCollections(rule)
        case .collection(let id): [id]
        case .label, .rejected, .stars, .keyword, .noKeyword, .numberOfKeywords, .captured, .kind, .folder,
             .pathContains: []
        }
    }

    /// Slow and simple: asks every rule about one item, as decision 0023 describes them.
    private func holds(_ rule: CollectionRule, for item: MediaItem) -> Bool {
        let keywordIDs = itemKeywords[item.id] ?? []
        switch rule {
        case .all(let rules): return !rules.contains { !holds($0, for: item) }
        case .any(let rules): return rules.contains { holds($0, for: item) }
        case .not(let rule): return !holds(rule, for: item)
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
        case .keyword(let id, includesNested: true):
            return keywordIDs.contains { isInside($0, id) { storedKeywords[$0]?.parentID } }
        case .captured(let range):
            guard let date = item.captureDate else { return false }
            return date >= range.from ?? .min && (range.before.map { date < $0 } ?? true)
        case .kind(let kind): return item.kind == kind
        case .folder(let id, includesSubfolders: false): return item.folderID == id
        case .folder(let id, includesSubfolders: true):
            return isInside(item.folderID, id) { storedFolders[$0]?.parentID }
        case .pathContains(let text):
            // Bytes, because Swift compares strings by whole characters: for it, "/" isn't in
            // a slash that an accent follows. The path of the root folder is left out.
            let rootPath = storedFolders.values.first { $0.parentID == nil }?.path.canonicalKey ?? ""
            return Array(item.path.canonicalKey.utf8.dropFirst(rootPath.utf8.count))
                .contains(Array(text.canonicalText.utf8))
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
