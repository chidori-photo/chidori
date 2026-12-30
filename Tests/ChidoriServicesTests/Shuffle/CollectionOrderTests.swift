// Scenarios: features/collections/open-a-smart-collection.feature
import Testing
import ChidoriDomain
@testable import ChidoriServices
@testable import ChidoriPersistence

private typealias Catalog = CatalogStore & CatalogWriter & ShuffleCatalog & SmartCollectionCatalog
    & KeywordCatalog & FolderTestSeeding

/// Photos and videos in six folders, with equal names, equal and missing dates, labels and
/// missing files. Both kinds of catalog give them the same IDs.
private struct Library {
    static let seed = ShuffleSeed(rawValue: 500)
    let catalog: any Catalog
    let sessions: OrderingSessions
    let root: Int64

    init(_ kind: CatalogKind) throws {
        let catalog: any Catalog = switch kind {
        case .fake: FakeCatalog()
        case .grdb: try CatalogDatabase(path: ":memory:")
        }
        self.catalog = catalog
        sessions = OrderingSessions(
            catalog: catalog, seed: Self.seed,
            makeSeed: { ShuffleSeed(rawValue: 1) })
        root = try catalog.addRootFolder(AddRootFolderCommand(
            volumeIdentity: try #require(VolumeIdentity(networkServer: "nas.local", share: "photos")),
            rootPath: try RelativePath("Library"))).id
        var ids = ["Library": root]
        for path in ["Library/Trip", "Library/Trip 2", "Library/Trip/Day", "Library/Trip/Day/Late", "Library/Zoo"] {
            let parent = path.split(separator: "/").dropLast().joined(separator: "/")
            ids[path] = try catalog.seedFolder(
                parentID: try #require(ids[parent]), path: path, indexState: .indexed).id
        }
        var random = SplitMix64(seed: 7)
        func pick<Value>(_ values: [Value]) -> Value { values[Int(random.next() % UInt64(values.count))] }
        // Not in the order of the paths, or the IDs alone would sort equal names correctly.
        for path in ids.keys.sorted().reversed() {
            for number in 0..<12 {
                let date: Int64? = pick([nil, 0, 40_000_000_000, 90_000_000_000])
                let isVideo = number.isMultiple(of: 5)
                try catalog.upsertMediaItems([MediaItemDraft(
                    volumeID: 1, folderID: try #require(ids[path]), kind: isVideo ? .video : .photo,
                    path: RelativePath("\(path)/\(number)"),
                    metadata: isVideo
                        ? .video(VideoMetadata(captureDate: date)) : .photo(PhotoMetadata(captureDate: date)),
                    fileSize: 1, modifiedAt: pick([100, 200, 300]), dateAdded: pick([10, 20, 30]))])
            }
        }
        for (id, label) in [(3, Label.red), (17, .red), (18, .blue), (30, .red), (41, .green), (60, .red)] {
            _ = try catalog.setMediaItemColorLabels(ids: [Int64(id)], label: label)
        }
        try catalog.markMediaItemsMissing(ids: [30, 31])
        _ = try catalog.markFolderMissing(folderID: try #require(ids["Library/Trip/Day/Late"]))
    }

    func save(_ rule: CollectionRule) throws -> Int64 {
        try catalog.createSmartCollection(
            named: CollectionName("Some \(catalog.smartCollections().count)"), rules: RuleTree(rule)).id
    }

    /// One with a shared collection, so that the search needs a layer of its own.
    func collections() throws -> [Int64] {
        let red = try save(.label(.red))
        return [
            red, try save(.kind(.photo)), try save(.label(.purple)), try save(.not(.kind(.unsupported))),
            try save(.all([.any([.collection(red), .kind(.video)]), .not(.collection(red))])),
        ]
    }

    /// All items of the library that a smart collection has.
    func items(_ id: Int64) async throws -> [MediaItem] {
        try catalog.mediaItems(ids: try await catalog.itemIDs(inSmartCollection: id))
    }
}

// MARK: - Its photos in the order that I chose

@Test(arguments: CatalogKind.allCases, StoredSortOrder.allCases)
func aSmartCollectionIsSortedAcrossAllFolders(kind: CatalogKind, order: StoredSortOrder) async throws {
    let library = try Library(kind)
    var counts: [Int] = []
    for id in try library.collections() {
        let update = try await library.sessions.start(.collection(id), sortedBy: order)
        let items = try await library.items(id)
        #expect(update.itemIDs == FolderSort.sorted(items, by: order).map(\.id), "\(id)")
        #expect(update.session.lastItemID == 72)
        counts.append(items.count)
    }
    #expect(counts == [4, 54, 0, 72, 17])
}

/// The groups of a smart collection's photos, found one photo after the other instead of with a
/// query. Everything else comes from the real catalog.
private struct SimpleGroups: ShuffleCatalog {
    let catalog: CatalogDatabase

    func shuffleInput(
        of population: Population, for configuration: ShuffleConfiguration,
        checkCancellation: @escaping @Sendable () throws -> Void
    ) async throws -> PopulationInput {
        guard case .collection(let id) = population else {
            return try await catalog.shuffleInput(
                of: population, for: configuration, checkCancellation: checkCancellation)
        }
        let whole = try WholeCatalog(catalog)
        let collections = try catalog.smartCollections().map { try catalog.smartCollection(id: $0.id) }
        let items = try whole.items(in: id, of: Dictionary(uniqueKeysWithValues: collections.map { ($0.id, $0) }))
        let missing = items.filter(\.isMissing).map(\.id), present = items.filter { !$0.isMissing }
        let lastItemID = whole.items.keys.max() ?? 0
        guard let grouping = configuration.grouping else {
            return PopulationInput(
                input: try ShuffleInput(ungrouped: present.map(\.id), missingItemIDs: missing), lastItemID: lastItemID)
        }
        let tree = try ShuffleFolderTree(whole.folders.values.map { .init(folderID: $0.id, parentID: $0.parentID) })
        let shuffled = present.map { item in
            let group: ShuffleGroupKey = switch grouping {
            case .folder: .folder(item.folderID)
            case .topLevelFolder: .folder(tree.topLevelFolder(of: item.folderID) ?? 0)
            case .captureYear: .captureYear(item.captureDate)
            case .captureMonth: .captureMonth(item.captureDate)
            case .captureDay: .captureDay(item.captureDate)
            case .colorLabel: .colorLabel(item.colorLabel)
            case .kind: .kind(item.kind)
            }
            return ShuffleItem(id: item.id, group: group)
        }
        let needsTree = configuration.needsFolderTree || grouping == .topLevelFolder
        return PopulationInput(
            input: try ShuffleInput(
                shuffled, groupedBy: grouping, in: needsTree ? tree : nil, missingItemIDs: missing),
            lastItemID: lastItemID)
    }

    func itemIDs(
        of population: Population, newerThan itemID: Int64?, checkCancellation: @escaping @Sendable () throws -> Void
    ) async throws -> PopulationItemIDs {
        try await catalog.itemIDs(of: population, newerThan: itemID, checkCancellation: checkCancellation)
    }

    func sortedItemIDs(of population: Population, by order: StoredSortOrder) async throws -> PopulationItemIDs {
        try await catalog.sortedItemIDs(of: population, by: order)
    }
}

/// The groups and the folder tree decide a random order. So if finding them in a simple way gives
/// the same one, the catalog reads the right ones for each item.
@Test(arguments: [
    .uniform, .hierarchical(), .distributed(by: .captureMonth, runLimit: nil),
] as [ShuffleConfiguration] + ShuffleGrouping.allCases.map { .stratified(by: $0, runLimit: nil) })
func aSmartCollectionIsShuffledFromTheRootFolderDown(configuration: ShuffleConfiguration) async throws {
    let library = try Library(.grdb)
    let simple = OrderingSessions(
        catalog: SimpleGroups(catalog: try #require(library.catalog as? CatalogDatabase)),
        seed: Library.seed, makeSeed: { ShuffleSeed(rawValue: 1) })
    #expect(try library.collections() == [1, 2, 3, 4, 5])
    for id in try library.catalog.smartCollections().map(\.id) {
        let shown = try await library.sessions.start(.collection(id), configuration: configuration).itemIDs
        #expect(Set(shown) == Set(try await library.items(id).map(\.id)), "\(id)")
        #expect(shown.count == Set(shown).count)
        #expect(try await simple.start(.collection(id), configuration: configuration).itemIDs == shown)
    }
    // With everything in it, the groups are those of the root folder with subfolders.
    let all = try await library.sessions.start(.collection(4), configuration: configuration).session
    let read = try await library.sessions.start(
        Population(folderID: library.root, includesSubfolders: true), configuration: configuration).session
    #expect(Set(all.snapshot.itemIDs) == Set(read.snapshot.itemIDs))
    #expect(all.snapshot.itemIDs != read.snapshot.itemIDs, "folder 1 has a seed of its own")
}

@Test func equalIDsOfAFolderAndASmartCollectionGiveDifferentOrders() async throws {
    let library = try Library(.grdb)
    let id = try library.save(.folder(1, includesSubfolders: false))
    try #require(id == 1 && library.root == 1)
    let folder = try await library.sessions.start(Population(folderID: 1), configuration: .uniform)
    let collection = try await library.sessions.start(.collection(1), configuration: .uniform)
    #expect(Set(folder.itemIDs) == Set(collection.itemIDs))
    #expect(folder.itemIDs != collection.itemIDs)
    #expect(folder.session.population != collection.session.population)
    // The same again, as after a restart.
    #expect(try await Library(.grdb).sessions.start(Population(folderID: 1), configuration: .uniform).itemIDs
        == folder.itemIDs)
    #expect(try await library.sessions.start(.collection(1), configuration: .uniform).itemIDs
        == collection.itemIDs)
}

// MARK: - Why it can't be opened

@Test(arguments: CatalogKind.allCases, [nil, .filename] as [StoredSortOrder?])
func aSmartCollectionThatNamesADeletedKeywordHasNoOrder(kind: CatalogKind, order: StoredSortOrder?) async throws {
    let library = try Library(kind)
    let keywords = PhotoKeywords(catalog: library.catalog, writer: library.catalog)
    _ = try keywords.add(typed: "Rome", to: library.catalog.mediaItems(ids: [1]))
    let rome = try #require(try keywords.all().keywords.first).id
    let notRome = try library.save(.not(.keyword(rome, includesNested: true)))
    let user = try library.save(.collection(notRome))
    _ = try library.catalog.deleteKeyword(rome)
    let named = try library.catalog.smartCollection(id: notRome).reference
    for (id, error) in [
        (notRome, CatalogError.deletedTargets([.keyword(rome)], of: named)),
        (user, .deletedTargets([.keyword(rome)], of: named)),
        (99, .smartCollectionNotFound(99)),
    ] {
        await #expect(throws: error) {
            _ = if let order {
                try await library.sessions.start(.collection(id), sortedBy: order)
            } else {
                try await library.sessions.start(.collection(id), configuration: .uniform)
            }
        }
    }
}

// MARK: - A slow one

/// Cancels the task as soon as SQLite begins to look through the items.
@Test(arguments: [nil, .captureDate] as [StoredSortOrder?])
func openingASmartCollectionEndsInTheMiddleOfTheSearch(order: StoredSortOrder?) async throws {
    let library = try Library(.grdb)
    let id = try library.save(.label(.red))
    let catalog = try #require(library.catalog as? CatalogDatabase)
    try await catalog.dbQueue.write { db in
        db.trace { event in
            guard "\(event)".contains("media_items AS items") else { return }
            withUnsafeCurrentTask { $0?.cancel() }
        }
    }
    await #expect(throws: CancellationError.self) {
        _ = if let order {
            try await library.sessions.start(.collection(id), sortedBy: order).session.lastItemID
        } else {
            // Nothing else looks whether it was canceled, as while no photo is found.
            try await catalog.shuffleInput(
                of: .collection(id), for: .stratified(by: .folder), checkCancellation: {}).lastItemID
        }
    }
}

// MARK: - Nothing moves

@Test(arguments: [nil, .filename] as [StoredSortOrder?], [
    OrderingRefresh.whileIndexing, .afterChanges, .indexingEnded,
])
func anOpenSmartCollectionStaysAsItWas(order: StoredSortOrder?, reason: OrderingRefresh) async throws {
    let library = try Library(.grdb)
    let id = try library.save(.label(.red))
    func open() async throws -> OrderingUpdate {
        if let order {
            try await library.sessions.start(.collection(id), sortedBy: order)
        } else {
            try await library.sessions.start(.collection(id), configuration: .uniform)
        }
    }
    let shown = try await open()
    // One leaves and two come.
    _ = try library.catalog.setMediaItemColorLabels(ids: [3], label: nil)
    _ = try library.catalog.setMediaItemColorLabels(ids: [70, 71], label: .red)

    let update = try await library.sessions.refresh(reason, of: .collection(id))
    #expect(update.map(\.itemIDs) ?? shown.itemIDs == shown.itemIDs)
    #expect(update.map(\.revision) ?? shown.revision == shown.revision)
    #expect(Set(try await open().itemIDs) == [17, 30, 60, 70, 71])
}

// MARK: - Update

@Test(arguments: CatalogKind.allCases, StoredSortOrder.allCases)
func anUpdateSortsWhatTheRulesFindNow(kind: CatalogKind, order: StoredSortOrder) async throws {
    let library = try Library(kind)
    let id = try library.save(.label(.red))
    let before = try await library.sessions.start(.collection(id), sortedBy: order)
    _ = try library.catalog.setMediaItemColorLabels(ids: [3], label: nil)
    _ = try library.catalog.setMediaItemColorLabels(ids: [1, 40, 71], label: .red)

    let update = try #require(try await library.sessions.refresh(.update, of: .collection(id)))
    #expect(Set(update.itemIDs) == [1, 17, 30, 40, 60, 71])
    #expect(update.itemIDs == FolderSort.sorted(try await library.items(id), by: order).map(\.id))
    #expect(update.revision > before.revision)
    // Nothing has changed since.
    #expect(try await library.sessions.refresh(.update, of: .collection(id))?.revision == update.revision)
}

@Test(arguments: CatalogKind.allCases)
func anUpdateOfARandomOrderPutsNewPhotosAtTheEnd(kind: CatalogKind) async throws {
    let library = try Library(kind)
    let id = try library.save(.kind(.video))
    let before = try await library.sessions.start(.collection(id), configuration: .stratified(by: .folder)).itemIDs
    try #require(before.count == 18)
    let red = try library.save(.all([.label(.red), .kind(.photo)]))
    let (gone, new) = (Set(before.prefix(2)), Set(try await library.items(red).map(\.id)))
    let rules = try RuleTree(.any([.collection(red), .all([.kind(.video), .not(.label(.purple))])]))
    try library.catalog.setRules(rules, ofSmartCollection: id)
    _ = try library.catalog.setMediaItemColorLabels(ids: Array(gone), label: .purple)

    let update = try #require(try await library.sessions.refresh(.update, of: .collection(id)))
    let stayed = before.filter { !gone.contains($0) }
    #expect(update.itemIDs.prefix(stayed.count) == stayed[...])
    #expect(Set(update.itemIDs.dropFirst(stayed.count)) == new)
    #expect(!update.session.needsBalancing)
}

/// It only compares two sets, and sorting millions of names takes longer than finding them.
@Test func anUpdateOfARandomOrderSortsNothing() async throws {
    let library = try Library(.grdb)
    let id = try library.save(.label(.red))
    _ = try await library.sessions.start(.collection(id), configuration: .uniform)
    let catalog = try #require(library.catalog as? CatalogDatabase)
    let statements = LockedList<String>()
    try await catalog.dbQueue.write { $0.trace { statements.append("\($0)") } }
    _ = try #require(try await library.sessions.refresh(.update, of: .collection(id)))
    let reads = statements.values.filter { $0.contains("media_items AS items") }
    #expect(!reads.isEmpty)
    #expect(reads.filter { $0.contains("canonical_name") } == [])
}

/// Whatever asks for it, a folder is never updated for this reason: its refreshes do that.
@Test func anUpdateIsOnlyForSmartCollections() async throws {
    let library = try Library(.grdb)
    let folder = Population(folderID: library.root)
    _ = try await library.sessions.start(folder, sortedBy: .filename)
    #expect(try await library.sessions.refresh(.update, of: folder) == nil)
}

@Test(arguments: [nil, .captureDate] as [StoredSortOrder?])
func anUpdateEndsInTheMiddleOfTheSearch(order: StoredSortOrder?) async throws {
    let library = try Library(.grdb)
    let id = try library.save(.label(.red))
    let before = if let order {
        try await library.sessions.start(.collection(id), sortedBy: order)
    } else {
        try await library.sessions.start(.collection(id), configuration: .uniform)
    }
    _ = try library.catalog.setMediaItemColorLabels(ids: [3], label: nil)
    let catalog = try #require(library.catalog as? CatalogDatabase)
    let sessions = library.sessions
    let hasStopped = LockedList<Bool>()
    try await catalog.dbQueue.write { db in
        db.trace { event in
            guard "\(event)".contains("media_items AS items"), hasStopped.values.isEmpty else { return }
            hasStopped.append(true)
            withUnsafeCurrentTask { $0?.cancel() }
        }
    }
    // The canceled read is tried again, as when a newer request has replaced it.
    let update = try #require(try await sessions.refresh(.update, of: .collection(id)))
    #expect(hasStopped.values == [true])
    #expect(update.itemIDs == before.itemIDs.filter { $0 != 3 })
}

@Test(arguments: CatalogKind.allCases)
func howManyPhotosNoLongerFitIsCounted(kind: CatalogKind) async throws {
    let library = try Library(kind)
    let id = try library.save(.label(.red))
    let shown = try await library.sessions.start(.collection(id), sortedBy: .captureDate).itemIDs
    let service = SmartCollections(catalog: library.catalog, writer: library.catalog)
    #expect(try await service.changes(in: id, since: shown).isEmpty)
    _ = try library.catalog.setMediaItemColorLabels(ids: [3], label: nil)
    _ = try library.catalog.setMediaItemColorLabels(ids: [70, 71], label: .red)
    #expect(try await service.changes(in: id, since: shown) == FitChanges(leavingCount: 1, arrivingCount: 2))
    await #expect(throws: CatalogError.smartCollectionNotFound(99)) {
        _ = try await service.changes(in: 99, since: shown)
    }
}
