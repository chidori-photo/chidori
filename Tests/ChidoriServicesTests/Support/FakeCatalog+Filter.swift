import ChidoriDomain
import ChidoriServices

extension FakeCatalog: FilterCatalog {
    func itemIDs(matching filter: MediaFilter, in population: Population) async throws -> Set<Int64> {
        let all = try itemIDs(of: population, newerThan: nil, checkCancellation: {}).itemIDs
        let tree = try keywordTree()
        return Set(all.filter { id in
            let given = itemKeywords[id] ?? []
            // What a keyword is nested in counts too.
            let has = Set(given.flatMap { tree.path(of: $0).map(\.id) })
            return has.isSuperset(of: filter.keywordIDs)
                && (filter.labels.isEmpty || filter.labels.contains(storedMediaItems[id]?.colorLabel))
        })
    }
}
