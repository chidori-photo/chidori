import ChidoriDomain
import ChidoriPersistence
import Foundation

/// Creates the smart collections of LightCraft, with their folders, in the copy of the catalog
/// (#470, section 4), and compares what each finds with LightCraft.
struct CollectionPlacer {
    private struct Placed {
        let state: TakeoverReport.Collection.State
        var id: Int64?
        var photos: Int?
        var refusals: [CollectionRefusal] = []
        var keywordRules: [TakeoverReport.Collection.KeywordRule] = []
        var differences: [TakeoverReport.Collection.Difference] = []
        var isCompared = true
        /// How many of the photos that both programs have are in it, in either of the two.
        var comparedPhotos = 0
        var changes: [TakeoverReport.Collection.Change] = []
    }

    private let catalog: CatalogDatabase
    private let albums: [LightCraftAlbum]
    private let albumsByID: [UInt64: LightCraftAlbum]
    private let filters: [UInt64: AlbumFilter]
    /// How many albums are in the longest row that begins with each.
    private let chains: [UInt64: Int]
    private var translator: RuleTranslator
    private var lightCraft: LightCraftRules
    private let photos: SharedPhotos?
    private let before: TakenBefore.Collections
    /// Those of earlier runs that chidori still has, in whatever place and with whatever rules.
    private let treeBefore: CollectionTree

    private var placed: [UInt64: Placed] = [:]
    private var folders: [UInt64: Result<Int64, CollectionRefusal>] = [:]
    /// What this run has created, for the next ones.
    private(set) var taken = TakenBefore.Collections()
    /// The same folders in the order in which they were made.
    private var newFolders: [(album: UInt64, id: Int64)] = []

    /// - Parameter photos: Nil only without smart albums.
    init(
        _ library: LightCraftLibrary, _ translator: RuleTranslator, _ photos: SharedPhotos?, before: TakenBefore.Collections,
        in catalog: CatalogDatabase
    ) throws {
        self.catalog = catalog
        albums = library.albums
        self.translator = translator
        self.photos = photos
        self.before = before
        albumsByID = Dictionary(uniqueKeysWithValues: albums.map { ($0.id, $0) })
        let filters = try library.smartAlbumFilters()
        self.filters = filters
        chains = Self.chains(filters)
        lightCraft = LightCraftRules(filters, labelNames: library.labelNames, photos?.keywords ?? KeywordSets())
        treeBefore = try catalog.collectionTree()
    }

    private static func chains(_ filters: [UInt64: AlbumFilter]) -> [UInt64: Int] {
        var chains: [UInt64: Int] = [:]
        func chain(_ id: UInt64) -> Int {
            guard let filter = filters[id] else { return 0 }
            if let known = chains[id] { return known }
            // Ends a loop. Those on it are refused anyway, and all that use them.
            chains[id] = 0
            let chain = 1 + (filter.usedAlbumIDs.map(chain).max() ?? 0)
            chains[id] = chain
            return chain
        }
        for id in filters.keys { _ = chain(id) }
        return chains
    }

    /// - Parameter progress: Called after each collection. Nothing more is written if it throws.
    mutating func placeAll(_ progress: () throws -> Void) throws {
        for album in albums {
            try place(album)
            try progress()
        }
    }

    /// Places an album after all that it uses. Those that would never end are refused before.
    private mutating func place(_ album: LightCraftAlbum) throws {
        guard placed[album.id] == nil, let filter = filters[album.id] else { return }
        if let earlier = before.collections[album.id] {
            let isThere = treeBefore.collections.contains { $0.id == earlier.id }
            placed[album.id] = isThere ? try compare(earlier, with: album) : Placed(state: .removedInChidori)
            return
        }
        guard !isOnALoop(album.id) else {
            placed[album.id] = Placed(state: .refused, refusals: [.loop])
            return
        }
        guard chains[album.id] ?? 0 <= maxChain else {
            placed[album.id] = Placed(state: .refused, refusals: [.tooDeep])
            return
        }
        var used: [UInt64: Result<Int64, CollectionRefusal>] = [:]
        for id in filter.usedAlbumIDs {
            guard let album = albumsByID[id] else { continue }
            try place(album)
            used[id] = collection(for: album)
        }
        let translation = translator.translate(filter, using: used)
        guard let rules = translation.rules else {
            placed[album.id] = Placed(state: .refused, refusals: translation.refusals)
            return
        }
        placed[album.id] = try create(album, rules, translation.keywordRules)
    }

    private func collection(for album: LightCraftAlbum) -> Result<Int64, CollectionRefusal> {
        guard let placed = placed[album.id] else {
            return .failure(album.isFolder ? .usesFolder(path(of: album)) : .usesNormal(path(of: album)))
        }
        if let id = placed.id { return .success(id) }
        return .failure(placed.state == .removedInChidori ? .usesRemoved(path(of: album)) : .usesRefused(path(of: album)))
    }

    /// Whether the album uses itself, directly or through others.
    private func isOnALoop(_ id: UInt64) -> Bool {
        var found: Set<UInt64> = [], next = [id]
        while let user = next.popLast() {
            for used in filters[user]?.usedAlbumIDs ?? [] where found.insert(used).inserted { next.append(used) }
        }
        return found.contains(id)
    }

    // MARK: - Writing

    private mutating func create(
        _ album: LightCraftAlbum, _ rules: RuleTree, _ keywordRules: [TakeoverReport.Collection.KeywordRule]
    ) throws -> Placed {
        func refused(_ refusal: CollectionRefusal) -> Placed { Placed(state: .refused, refusals: [refusal]) }
        guard let name = try? CollectionName(album.name) else { return refused(.name) }
        let foldersBefore = newFolders.count
        var folderID: Int64?
        switch try album.parentID.map({ try folder($0) }) {
        case .success(let id): folderID = id
        case .failure(let refusal): return refused(refusal)
        case nil: break
        }
        let id = try withFreeName(name) { try catalog.createSmartCollection(named: $0, rules: rules, inFolder: folderID).id }
        let refusal: CollectionRefusal
        do {
            // Also shows that chidori can open it.
            let found = try catalog.allItemIDs(inSmartCollection: id)
            if let test = lightCraft.test(for: album.id), let comparison = photos?.compare(test, with: found) {
                let others = comparison.otherRules
                if others.itemIDs.isEmpty {
                    taken.collections[album.id] = .init(id: id, path: path(of: album), rules: album.rules ?? Data())
                    return Placed(
                        state: .new, id: id, photos: found.count, keywordRules: keywordRules,
                        differences: try differences(comparison), comparedPhotos: comparison.photos)
                }
                refusal = .findsOthers(more: others.more, fewer: others.fewer, paths: try paths(others.itemIDs))
            } else {
                refusal = .notComparable
            }
        } catch CatalogError.smartCollectionTooLarge {
            refusal = .tooLarge
        } catch CatalogError.deletedTargets {
            // Not its own, which were just found.
            refusal = .usesBroken
        }
        // Nothing uses it yet, and nothing else is in the folders that were made for it.
        try catalog.deleteSmartCollection(id)
        for folder in newFolders[foldersBefore...].reversed() {
            try catalog.deleteCollectionFolder(folder.id, expecting: catalog.collectionTree().contents(of: folder.id))
            folders[folder.album] = nil
            taken.folders[folder.album] = nil
        }
        newFolders.removeSubrange(foldersBefore...)
        return refused(refusal)
    }

    // MARK: - Comparing

    /// One of an earlier run stays as it is, whatever it finds. He may have changed it, or its photos.
    private mutating func compare(_ earlier: TakenBefore.Collections.Collection, with album: LightCraftAlbum) throws -> Placed {
        var placed = Placed(state: .takenBefore, id: earlier.id)
        if let old = try? AlbumFilter(earlier.rules), old.restrictions != filters[album.id]?.restrictions { placed.changes.append(.rules) }
        if !earlier.path.elementsEqual(path(of: album), by: { ExactText(text: $0) == ExactText(text: $1) }) { placed.changes.append(.place) }
        do {
            if let test = lightCraft.test(for: album.id),
               let photos, case let found = try catalog.allItemIDs(inSmartCollection: earlier.id) {
                var comparison = photos.compare(test, with: found)
                if !comparison.otherRules.itemIDs.isEmpty, let again = try translateAgain(album) {
                    comparison = photos.compare(test, with: found, translatedAgain: again)
                }
                placed.differences = try differences(comparison)
                placed.comparedPhotos = comparison.photos
            } else {
                placed.isCompared = false
            }
        } catch CatalogError.smartCollectionTooLarge, CatalogError.deletedTargets {
            placed.isCompared = false
        }
        return placed
    }

    /// What an album would find in chidori if this run took it over, with all that it uses. So it doesn't
    /// matter what was changed since an earlier run. Nil if that can't be said.
    private mutating func translateAgain(_ album: LightCraftAlbum) throws -> [Int64]? {
        var copies: [(album: UInt64, id: Int64)] = []
        var found: [Int64]?
        do {
            found = try copy(album.id, &copies).map { try catalog.allItemIDs(inSmartCollection: $0) }
        } catch CatalogError.smartCollectionTooLarge {
            found = nil
        }
        // Each before those that it uses.
        for copy in copies.reversed() { try catalog.deleteSmartCollection(copy.id) }
        return found
    }

    /// Only for an album that isn't on a loop and uses none that is.
    private mutating func copy(_ album: UInt64, _ copies: inout [(album: UInt64, id: Int64)]) throws -> Int64? {
        if let copy = copies.first(where: { $0.album == album }) { return copy.id }
        guard let filter = filters[album] else { return nil }
        var used: [UInt64: Result<Int64, CollectionRefusal>] = [:]
        for id in filter.usedAlbumIDs {
            guard let copy = try copy(id, &copies) else { return nil }
            used[id] = .success(copy)
        }
        guard let rules = translator.translate(filter, using: used).rules else { return nil }
        let id = try withFreeName(CollectionName("LightCraft")) {
            try catalog.createSmartCollection(named: $0, rules: rules, inFolder: nil).id
        }
        copies.append((album, id))
        return id
    }

    private func differences(_ comparison: SharedPhotos.Comparison) throws -> [TakeoverReport.Collection.Difference] {
        try TakeoverReport.Collection.Difference.Reason.allCases.compactMap { reason in
            try comparison.differences[reason].map {
                .init(reason: reason, more: $0.more, fewer: $0.fewer, paths: try paths($0.itemIDs))
            }
        }
    }

    private func paths(_ itemIDs: [Int64]) throws -> [String] { try catalog.mediaItems(ids: itemIDs).map(\.path.displayPath) }

    // MARK: - Folders and names

    /// Finds or creates a folder, with those that it is in. So a folder without any smart collection
    /// that chidori can have isn't created.
    private mutating func folder(_ id: UInt64) throws -> Result<Int64, CollectionRefusal> {
        if let known = folders[id] { return known }
        let result = try newFolder(id)
        folders[id] = result
        return result
    }

    private mutating func newFolder(_ id: UInt64) throws -> Result<Int64, CollectionRefusal> {
        if let own = before.folders[id] {
            return treeBefore.folders.contains { $0.id == own } ? .success(own) : .failure(.folderRemoved)
        }
        // The reader has checked that every folder is there.
        guard let album = albumsByID[id], let name = try? CollectionName(album.name) else { return .failure(.name) }
        var parentID: Int64?
        switch try album.parentID.map({ try folder($0) }) {
        case .success(let id): parentID = id
        case .failure(let refusal): return .failure(refusal)
        case nil: break
        }
        let own = try withFreeName(name) { try catalog.createCollectionFolder(named: $0, inFolder: parentID).id }
        taken.folders[id] = own
        newFolders.append((id, own))
        return .success(own)
    }

    /// Creates something with this name or, if that is taken in its folder, with a number after it.
    private func withFreeName(_ name: CollectionName, _ create: (CollectionName) throws -> Int64) throws -> Int64 {
        var id: Int64 = 0
        _ = try name.firstFree { name in
            do {
                id = try create(name)
                return false
            } catch CatalogError.collectionNameTaken {
                return true
            }
        }
        return id
    }

    // MARK: - The report

    private func path(of album: LightCraftAlbum) -> [String] {
        (album.parentID.flatMap { albumsByID[$0] }.map(path) ?? []) + [album.name]
    }

    func report() throws -> [TakeoverReport.Collection] {
        let tree = try catalog.collectionTree()
        let folders = Dictionary(uniqueKeysWithValues: tree.folders.map { ($0.id, $0) })
        func path(of folderID: Int64?) -> [String] {
            guard let folder = folderID.flatMap({ folders[$0] }) else { return [] }
            return path(of: folder.parentID) + [folder.name?.text ?? "?"]
        }
        let paths = Dictionary(uniqueKeysWithValues: tree.collections.map { ($0.id, path(of: $0.folderID) + [$0.name?.text ?? "?"]) })
        let now: [TakeoverReport.Collection] = albums.compactMap { album in
            placed[album.id].map { placed in
                TakeoverReport.Collection(
                    albumID: album.id, path: self.path(of: album), state: placed.state, id: placed.id,
                    chidoriPath: placed.id.flatMap { paths[$0] }, photos: placed.photos, reasons: placed.refusals,
                    keywordRules: placed.keywordRules, differences: placed.differences, isCompared: placed.isCompared,
                    comparedPhotos: placed.comparedPhotos, uncompared: uncompared(album.id), changes: placed.changes)
            }
        }
        // If he has deleted it in both, there is nothing left to say.
        let gone = before.collections.filter { filters[$0.key] == nil && paths[$0.value.id] != nil }.sorted { $0.key < $1.key }
        return now + gone.map { album, collection in
            TakeoverReport.Collection(
                albumID: album, path: collection.path, state: .removedInLightCraft, id: collection.id,
                chidoriPath: paths[collection.id], photos: nil, reasons: [], keywordRules: [], differences: [], isCompared: true,
                comparedPhotos: 0, uncompared: [], changes: [])
        }
    }

    private func uncompared(_ album: UInt64) -> [TakeoverReport.Collection.Uncompared] {
        PhotoResult.allCases.compactMap { reason in
            photos?.uncompared[album]?[reason].map { .init(reason: reason, count: $0) }
        }
    }
}
