import ChidoriDomain
import ChidoriServices

extension FakeCatalog: FilterCatalog {
    func itemIDs(matching filter: MediaFilter, in population: Population) async throws -> Set<Int64> {
        let all = try await itemIDs(of: population, newerThan: nil, checkCancellation: {}).itemIDs
        let tree = try keywordTree()
        return Set(all.filter { id in
            let given = itemKeywords[id] ?? []
            // What a keyword is nested in counts too.
            let has = Set(given.flatMap { tree.path(of: $0).map(\.id) })
            return has.isSuperset(of: filter.keywordIDs)
                && (filter.labels.isEmpty || filter.labels.contains(storedMediaItems[id]?.colorLabel))
                && fits(storedMediaItems[id]?.rating ?? .unrated, filter.rating)
        })
    }

    private func fits(_ rating: Rating, _ filter: RatingFilter?) -> Bool {
        switch (filter, rating) {
        case (nil, _), (.unrated, .unrated), (.rejected, .rejected): true
        case (.atLeast(let least), .stars(let stars)): stars >= least
        case (.notRejected, _): rating != .rejected
        default: false
        }
    }
}
