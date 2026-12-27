import ChidoriDomain
import ChidoriPersistence
import Foundation

/// What the photos in chidori get: decided for each item, and written for each keyword, label and
/// rating.
///
/// Nothing that chidori has is replaced. Where both programs, or two records of LightCraft, say
/// different things, chidori's stays, or none is given, and the report has it.
struct Gifts {
    var labels: [Label: [Int64]] = [:]
    var rejected: [Int64] = []
    /// By the position of the keyword in the library.
    var keywords: [[Int64]]
    var conflicts: [(itemID: Int64, kind: TakeoverReport.Conflict.Kind)] = []
    var labelsAlreadyThere = 0
    var rejectionsAlreadyThere = 0
    var onlyOnCopies = 0
    var unsupportedWithKeywords = 0
    var unsupportedRejected = 0
    var decidedBefore = 0
    var skippedKeywords: [Int]
    /// What this run has decided, for the next ones.
    var taken: [TakenBefore.Taken] = []
    var missing: Set<Int64> = []
    /// For every photo that both programs have, also for those that get nothing else.
    var datesAdded: [(itemID: Int64, imported: Int64)] = []

    init(_ matches: Matches, _ places: [KeywordPlace], before: TakenBefore) throws {
        keywords = Array(repeating: [], count: places.count)
        skippedKeywords = Array(repeating: 0, count: places.count)
        var start = 0
        while start < matches.claims.count {
            let item = matches.claims[start].item
            var end = start + 1
            while end < matches.claims.count, matches.claims[end].item.id == item.id { end += 1 }
            let claims = matches.claims[start..<end]
            // The first import counts if LightCraft has the file more than once. One that he deleted there only
            // counts if there is no other.
            if let imported = claims.lazy.filter({ !$0.isDeleted }).compactMap(\.imported).min() ?? claims.lazy.compactMap(\.imported).min() {
                datesAdded.append((item.id, imported))
            }
            try decide(item, claims, matches.keywordSets, places, before.aspects(ofItem: item.id))
            start = end
        }
    }

    /// - Parameter decided: What earlier runs have decided about the item.
    private mutating func decide(
        _ item: FoundItem.ID, _ claims: ArraySlice<Claim>, _ sets: [[Int]], _ places: [KeywordPlace], _ decided: Aspects
    ) throws {
        if claims.contains(where: { !$0.aspects.isDisjoint(with: decided) }) { decidedBefore += 1 }
        let open = claims.filter { !$0.aspects.subtracting(decided).isEmpty }
        guard !open.isEmpty else { return }
        var now: Aspects = []
        let originals = claims.filter { !$0.isCopy }

        let keywordSets = Set(open.lazy.filter { $0.aspects.subtracting(decided).contains(.keywords) }.map(\.keywords))
        if !keywordSets.isEmpty {
            if item.isSupported {
                now.insert(.keywords)
                for keyword in Set(keywordSets.flatMap { sets[Int($0)] }) {
                    if places[keyword].id != nil { keywords[keyword].append(item.id) } else { skippedKeywords[keyword] += 1 }
                }
            } else {
                unsupportedWithKeywords += 1
            }
        }

        if open.contains(where: { $0.aspects.subtracting(decided).contains(.label) }) {
            now.insert(.label)
            // One without a label contradicts one that has one: he may have removed it there.
            let labels = Set(originals.map(\.label))
            if labels.count > 1 {
                conflicts.append((item.id, .labelsOfSeveralRecords(
                    labels.compactMap(\.self).sorted { $0.rawValue < $1.rawValue }, isMissingOnOne: labels.contains(nil))))
            } else if let label = labels.first ?? nil {
                switch item.label {
                case nil: self.labels[label, default: []].append(item.id)
                case label: labelsAlreadyThere += 1
                case let own?: conflicts.append((item.id, .otherLabel(lightCraft: label, chidori: own)))
                }
            } else {
                onlyOnCopies += 1
            }
        }

        if open.contains(where: { $0.aspects.subtracting(decided).contains(.rejection) }) {
            if !item.isSupported {
                unsupportedRejected += 1
            } else {
                now.insert(.rejection)
                // A record that isn't rejected says that he wants to keep the photo.
                if originals.isEmpty || !originals.contains(where: \.isRejected) {
                    onlyOnCopies += 1
                } else if !originals.allSatisfy(\.isRejected) {
                    conflicts.append((item.id, .notRejectedInAllRecords))
                } else if item.rating == 0 {
                    rejected.append(item.id)
                } else if item.rating < 0 {
                    rejectionsAlreadyThere += 1
                } else {
                    conflicts.append((item.id, .stars(Int(item.rating))))
                }
            }
        }
        if item.isMissing, !now.isEmpty { missing.insert(item.id) }
        for claim in claims {
            let aspects = claim.aspects.intersection(now)
            guard !aspects.isEmpty else { continue }
            taken.append(.init(
                photoID: claim.photoID, itemID: item.id, fileSize: claim.fileSize, pathCheck: claim.pathCheck, aspects: aspects))
        }
    }

    /// The items that get something, each once.
    var itemIDs: Set<Int64> {
        labels.values.reduce(into: Set(rejected)) { $0.formUnion($1) }.union(keywords.joined())
    }

    /// Writes everything into the copy of the catalog. Returns how many photos really got each
    /// keyword. The others had it.
    func write(_ places: [KeywordPlace], to catalog: CatalogDatabase, _ progress: () throws -> Void) throws -> [Int] {
        for (label, ids) in labels.sorted(by: { $0.key.rawValue < $1.key.rawValue }) {
            try forEachBatch(ids, of: catalog, progress) { items in
                guard items.allSatisfy({ $0.colorLabel == nil }) else { throw CatalogError.invalidMediaItem }
                _ = try catalog.setMediaItemColorLabels(items, label: label)
            }
        }
        try forEachBatch(rejected, of: catalog, progress) { items in
            guard items.allSatisfy({ $0.rating == .unrated }) else { throw CatalogError.invalidMediaItem }
            _ = try catalog.setMediaItemRatings(items, rating: .rejected)
        }
        var given = Array(repeating: 0, count: keywords.count)
        for (position, ids) in keywords.enumerated() {
            guard let id = places[position].id else { continue }
            try forEachBatch(ids, of: catalog, progress) { items in
                given[position] += try catalog.addKeywords([.existing(id)], moving: [], to: items).photos.count
            }
        }
        return given
    }

    private func forEachBatch(
        _ ids: [Int64], of catalog: CatalogDatabase, _ progress: () throws -> Void, _ body: ([MediaItem]) throws -> Void
    ) throws {
        for start in stride(from: 0, to: ids.count, by: 10_000) {
            try autoreleasepool {
                let batch = Array(ids[start..<min(start + 10_000, ids.count)])
                try body(catalog.mediaItems(ids: batch))
                // Nobody looked at these photos in chidori, so none has to be read once more.
                catalog.endDueReads(of: Set(batch))
                try progress()
            }
        }
    }
}
