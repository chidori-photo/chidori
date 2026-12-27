import ChidoriDomain
import ChidoriPersistence
import Foundation
import GRDB

/// A photo as the rules of a smart album see it.
struct RulePhoto {
    /// The full path in lower case, with "/" between the names.
    var path: String
    /// Such as `2019-07-14T15:21:07`. Empty if it is unknown.
    var captured: String
    /// The position in `KeywordSets.sets`.
    var keywords: Int32
    var label: Label?
    var isRejected: Bool
    /// Recently deleted, or only browsed. LightCraft has it in no smart album.
    var isHidden: Bool
}

/// The keywords of photos. Millions of photos share some thousand sets, so a rule about keywords is
/// only asked once for each set.
struct KeywordSets {
    struct Members: Hashable {
        /// Positions in `texts`, in order.
        var texts: [Int32]
        /// How many keywords these are to the program whose photo has them. In chidori, that can be more
        /// than the texts, because LightCraft doesn't know some, or fewer, because several are one there.
        var count: Int
    }

    /// As LightCraft stores them, but in lower case: `places|italy`.
    private(set) var texts: [String] = []
    /// The levels of each, as they were.
    private(set) var levels: [[String]] = []
    private(set) var sets: [Members] = []
    private var textPositions: [ExactText: Int32] = [:]
    private var setPositions: [Members: Int32] = [:]

    mutating func position(ofText text: String) -> Int32 {
        if let known = textPositions[ExactText(text: text)] { return known }
        texts.append(lowercasedAsInLightCraft(text))
        levels.append(keywordLevels(text))
        let position = Int32(texts.count - 1)
        textPositions[ExactText(text: text)] = position
        return position
    }

    /// For a photo of LightCraft.
    mutating func position(ofTexts texts: [Int32]) -> Int32 { position(of: Members(texts: texts, count: count(texts))) }

    /// As LightCraft counts them (`Photo::keyword_count`): a keyword with all its levels is one, spaces
    /// around it don't matter, and text without anything in it is none.
    func count(_ texts: [Int32]) -> Int {
        Set(texts.map { ExactText(text: trimmedText(self.texts[Int($0)])) }.filter { !$0.text.isEmpty }).count
    }

    mutating func position(of set: Members) -> Int32 {
        if let known = setPositions[set] { return known }
        sets.append(set)
        let position = Int32(sets.count - 1)
        setPositions[set] = position
        return position
    }
}

extension RulePhoto {
    init(_ photo: LightCraftPhoto, _ keywords: inout KeywordSets) {
        let texts = Set(photo.storedKeywords.map { keywords.position(ofText: $0) }).sorted()
        self.init(
            path: comparedPath(photo.path ?? ""), captured: photo.captured ?? "", keywords: keywords.position(ofTexts: texts),
            label: photo.label, isRejected: photo.flag == .reject, isHidden: photo.isDeleted || photo.isBrowsed)
    }
}

/// The photos of LightCraft that can't be compared, because nobody knows which one in chidori each is.
/// There can be millions, so they are only counted, for each smart album that has them.
struct UncomparedPhotos {
    private let filters: [UInt64: AlbumFilter]
    private let labelNames: [Label: String]
    private let batchSize: Int
    private var photos: [(photo: RulePhoto, reason: PhotoResult)] = []
    private var keywords = KeywordSets()
    private var counts: [UInt64: [PhotoResult: Int]] = [:]

    init(_ filters: [UInt64: AlbumFilter], labelNames: [Label: String], batchSize: Int = 50_000) {
        self.filters = filters
        self.labelNames = labelNames
        self.batchSize = batchSize
    }

    mutating func add(_ photo: LightCraftPhoto, _ reason: PhotoResult) {
        photos.append((RulePhoto(photo, &keywords), reason))
        if photos.count >= batchSize { countBatch() }
    }

    /// How many there are in each smart album. LightCraft counts virtual copies as photos too.
    mutating func countAll() -> [UInt64: [PhotoResult: Int]] {
        countBatch()
        return counts
    }

    private mutating func countBatch() {
        // It asks each set of keywords only once, so it needs to know all those of the batch.
        var rules = LightCraftRules(filters, labelNames: labelNames, keywords)
        for album in filters.keys {
            guard let isInAlbum = rules.test(for: album) else { continue }
            for (photo, reason) in photos where isInAlbum(photo) { counts[album, default: [:]][reason, default: 0] += 1 }
        }
        photos.removeAll(keepingCapacity: true)
        keywords = KeywordSets()
    }
}

/// The photos of LightCraft that chidori has too, noted while they are matched. Without smart
/// albums, nobody needs them.
struct MatchedRecords {
    struct Record {
        let itemID: Int64
        let photo: RulePhoto
    }

    fileprivate(set) var records: [Record] = []
    fileprivate(set) var keywords = KeywordSets()
    /// For photos that chidori has in another place: how LightCraft's path to the volume begins.
    fileprivate(set) var volumesOfMoved: [Int64: String] = [:]
    /// All others.
    var uncompared: UncomparedPhotos

    init(_ library: LightCraftLibrary) throws {
        uncompared = UncomparedPhotos(try library.smartAlbumFilters(), labelNames: library.labelNames)
    }

    /// - Parameter movedOn: The mount point in its path, if chidori has it in another place.
    mutating func add(_ photo: LightCraftPhoto, itemID: Int64, movedOn volume: String?) {
        records.append(Record(itemID: itemID, photo: RulePhoto(photo, &keywords)))
        if let volume { volumesOfMoved[itemID] = volume }
    }
}

/// A path as LightCraft looks for text in it.
private func comparedPath(_ path: String) -> String { withSlashes(lowercasedAsInLightCraft(path)) }

/// The photos that both programs have, with what each of them knows about them. It tells how a smart
/// collection in chidori differs from the one in LightCraft, and why.
///
/// There are two possible causes. Either chidori knows something else about a photo, such as fewer
/// keywords, because he left one out. Then the collection is right, and he has to know. Or its rules
/// don't say the same as in LightCraft. To tell them apart, `compare` also asks LightCraft's rules
/// about the photos as chidori knows them. If that gives anything else than the collection in chidori,
/// even for one photo, it is the rules.
struct SharedPhotos {
    typealias Reason = TakeoverReport.Collection.Difference.Reason

    /// What chidori knows about a photo.
    private struct Item {
        let id: Int64
        let isSupported: Bool
        let label: Label?
        let isRejected: Bool
        let captured: String
        var keywords: Int32 = 0
        /// Its records in LightCraft, such as an original and its virtual copies. Each comes with
        /// whether chidori knows the same about it, which saves the second question.
        let records: Range<Int>
    }

    struct Comparison {
        struct Photos {
            private(set) var more = 0
            private(set) var fewer = 0
            /// A few of them.
            private(set) var itemIDs: [Int64] = []

            mutating func add(_ itemID: Int64, isMore: Bool) {
                if isMore { more += 1 } else { fewer += 1 }
                if itemIDs.count < 3 { itemIDs.append(itemID) }
            }
        }

        /// Those that are only in one of the two collections.
        var differences: [Reason: Photos] = [:]
        /// Those for which the rules don't say the same.
        var otherRules = Photos()
        /// How many are in either of the two.
        var photos = 0
    }

    private var photos: [RulePhoto] = []
    private var isSame: [Bool] = []
    private var items: [Item] = []
    private var movedPaths: [Int64: String] = [:]
    /// For each set of keywords, the one without those that he left out.
    private var withoutLeftOut: [Int32] = []
    /// For each of these sets, the one that chidori makes of it if several keywords, or several ways to
    /// write one, are the same keyword there.
    private var merged: [Int32] = []
    private(set) var keywords: KeywordSets
    /// For each smart album, how many of its photos in LightCraft can't be compared.
    let uncompared: [UInt64: [PhotoResult: Int]]

    var count: Int { items.count }

    /// Reads what the copy of the catalog has after everything else was taken over.
    init(
        _ matched: consuming MatchedRecords, _ library: LightCraftLibrary, _ places: [KeywordPlace], in catalog: CatalogDatabase, file: URL
    ) throws {
        uncompared = matched.uncompared.countAll()
        keywords = matched.keywords
        let records = matched.records.sorted { $0.itemID < $1.itemID }
        guard !records.isEmpty else { return }
        photos = records.map(\.photo)

        let leftOut = keywords.levels.map { levels in library.position(ofKeyword: levels).map { places[$0] == .leftOut } ?? false }
        for set in keywords.sets {
            withoutLeftOut.append(keywords.position(ofTexts: set.texts.filter { !leftOut[Int($0)] }))
        }
        var textsByID: [Int64: [Int32]] = [:]
        for (keyword, place) in zip(library.keywords, places) {
            if let id = place.id { textsByID[id, default: []].append(keywords.position(ofText: keyword.path.joined(separator: "|"))) }
        }
        // Also those that were just added.
        for set in keywords.sets {
            var ids: Set<Int64> = [], others: [Int32] = []
            for text in set.texts {
                let id = library.position(ofKeyword: keywords.levels[Int(text)]).flatMap { places[$0].id }
                if let id { ids.insert(id) } else { others.append(text) }
            }
            let texts = Set(ids.flatMap { textsByID[$0] ?? [] } + others)
            merged.append(keywords.position(of: .init(texts: texts.sorted(), count: ids.count + keywords.count(others))))
        }

        var configuration = Configuration()
        configuration.readonly = true
        let queue = try DatabaseQueue(path: file.path, configuration: configuration)
        try queue.read { db in
            var next = 0
            let rows = try Row.fetchCursor(
                db, sql: "SELECT id, kind <> 'unsupported', color_label, rating, capture_date FROM media_items ORDER BY id")
            while next < records.count, let row = try rows.next() {
                let id: Int64 = row[0], start = next
                while next < records.count, records[next].itemID == id { next += 1 }
                guard next > start else { continue }
                items.append(Item(
                    id: id, isSupported: row[1], label: (row[2] as String?).flatMap(Label.init), isRejected: (row[3] as Int64) < 0,
                    captured: (row[4] as Int64?).map(captureText) ?? "", records: start..<next))
            }
            // An item without keywords has no row here.
            let none = keywords.position(ofTexts: [])
            for position in items.indices { items[position].keywords = none }
            var position = 0, set = KeywordSets.Members(texts: [], count: 0)
            func finish() {
                guard position < items.count, set.count > 0 else { return }
                set.texts.sort()
                items[position].keywords = keywords.position(of: set)
                set = .init(texts: [], count: 0)
            }
            let links = try Row.fetchCursor(db, sql: "SELECT item_id, keyword_id FROM media_item_keywords ORDER BY item_id")
            while position < items.count, let link = try links.next() {
                let id: Int64 = link[0]
                if items[position].id < id {
                    finish()
                    while position < items.count, items[position].id < id { position += 1 }
                }
                guard position < items.count, items[position].id == id else { continue }
                // LightCraft doesn't know one that only chidori has. No text finds it, but it counts.
                set.texts += textsByID[link[1]] ?? []
                set.count += 1
            }
            finish()
        }
        try queue.close()

        for item in try catalog.mediaItems(ids: Array(matched.volumesOfMoved.keys)) {
            guard let volume = matched.volumesOfMoved[item.id] else { continue }
            movedPaths[item.id] = comparedPath(volume + "/" + item.path.displayPath)
        }
        isSame = Array(repeating: false, count: photos.count)
        for item in items where movedPaths[item.id] == nil {
            for record in item.records {
                let photo = photos[record]
                isSame[record] = !photo.isHidden && photo.keywords == item.keywords && photo.label == item.label
                    && photo.isRejected == item.isRejected && photo.captured.utf8.elementsEqual(item.captured.utf8)
            }
        }
    }

    /// - Parameters:
    ///   - isInAlbum: LightCraft's rules.
    ///   - found: What the collection has in chidori, also photos that LightCraft doesn't have.
    ///   - again: The same for the rules as they would be translated now, if `found` is from an earlier run.
    func compare(_ isInAlbum: LightCraftRules.Test, with found: [Int64], translatedAgain again: [Int64]? = nil) -> Comparison {
        var comparison = Comparison()
        var found = SortedIDs(found), again = again.map(SortedIDs.init)
        for item in items {
            let isFound = found.contains(item.id), isFoundAgain = again?.contains(item.id)
            var isInLightCraft = false, isExpected = false
            for record in item.records {
                let answer = isInAlbum(photos[record])
                isInLightCraft = isInLightCraft || answer
                isExpected = isExpected || (isSame[record] ? answer : isInAlbum(asInChidori(photos[record], item)))
            }
            if isExpected != isFound { comparison.otherRules.add(item.id, isMore: isFound) }
            if isInLightCraft || isFound { comparison.photos += 1 }
            if isInLightCraft != isFound {
                let reason: Reason = if isExpected == isFound {
                    reason(isInAlbum, item)
                } else {
                    // If it is wrong now too, no change since the earlier run is the cause.
                    isFoundAgain.map { $0 != isExpected } ?? false ? .wrongTranslation : .otherRules
                }
                comparison.differences[reason, default: .init()].add(item.id, isMore: isFound)
            }
        }
        return comparison
    }

    // MARK: - Why

    /// What chidori knows instead, one thing after the other. The path is LightCraft's as long as it
    /// is the same file, because the two can write it differently and compare it differently.
    private var steps: [(reason: Reason, change: (inout RulePhoto, Item) -> Void)] {
        [
            (.hidden, { photo, _ in photo.isHidden = false }),
            (.unsupported, { photo, item in
                guard !item.isSupported else { return }
                (photo.keywords, photo.isRejected, photo.captured) = (item.keywords, item.isRejected, item.captured)
            }),
            (.keywordLeftOut, { photo, _ in
                // One that only chidori uses has no such set, and nothing of it was left out.
                if Int(photo.keywords) < withoutLeftOut.count { photo.keywords = withoutLeftOut[Int(photo.keywords)] }
            }),
            (.mergedKeywords, { photo, _ in
                if Int(photo.keywords) < merged.count { photo.keywords = merged[Int(photo.keywords)] }
            }),
            (.otherKeywords, { photo, item in photo.keywords = item.keywords }),
            (.fileDate, { photo, item in if item.captured.isEmpty { photo.captured = "" } }),
            (.otherDate, { photo, item in photo.captured = item.captured }),
            (.otherLabel, { photo, item in photo.label = item.label }),
            (.otherRejection, { photo, item in photo.isRejected = item.isRejected }),
            (.moved, { photo, item in if let path = movedPaths[item.id] { photo.path = path } }),
        ]
    }

    private func asInChidori(_ photo: RulePhoto, _ item: Item) -> RulePhoto {
        RulePhoto(
            path: movedPaths[item.id] ?? photo.path, captured: item.captured, keywords: item.keywords, label: item.label,
            isRejected: item.isRejected, isHidden: false)
    }

    /// The first thing that changes the answer. At the end of the steps it is another one for sure.
    private func reason(_ isInAlbum: LightCraftRules.Test, _ item: Item) -> Reason {
        var records = photos[item.records].map(\.self)
        let answer = records.contains(where: isInAlbum)
        for step in steps {
            let before = records
            for position in records.indices { step.change(&records[position], item) }
            guard records.contains(where: isInAlbum) != answer else { continue }
            // Such as a virtual copy with another label. chidori has one photo for all of them.
            let shown = before.filter { !$0.isHidden }
            return shown.contains(where: isInAlbum) && !shown.allSatisfy(isInAlbum) ? .severalRecords : step.reason
        }
        return .otherRules
    }
}

/// Answers for IDs that are asked about in ascending order.
private struct SortedIDs {
    private let ids: [Int64]
    private var next = 0

    init(_ ids: [Int64]) { self.ids = ids.sorted() }

    mutating func contains(_ id: Int64) -> Bool {
        while next < ids.count, ids[next] < id { next += 1 }
        return next < ids.count && ids[next] == id
    }
}
