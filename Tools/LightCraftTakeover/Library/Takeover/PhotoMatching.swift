import ChidoriDomain
import Foundation
import GRDB

/// What became of a photo of LightCraft. The report counts each of them once.
public enum PhotoResult: String, Encodable, CaseIterable, Sendable {
    /// chidori has it at the same path.
    case found
    /// It isn't at its path, but there is exactly one photo elsewhere that it can be.
    case moved
    /// Everything that it has was decided by an earlier run.
    case takenBefore

    // Nothing is taken in these cases.
    /// chidori hasn't indexed its folder completely. A later run finds it.
    case notIndexed
    /// chidori knows its folder, and it isn't there.
    case gone
    case otherSize
    case otherPixels
    /// Several missing photos in chidori had this path and fit.
    case severalMissing
    /// There are photos elsewhere that it can be, but more than one, or one that can also be another
    /// photo of LightCraft.
    case ambiguous
    /// It, or a folder above it, has a second name that differs only by case or by how accents are stored.
    case secondSpelling
    /// LightCraft doesn't know how large the file is.
    case unknownSize
    /// Not below any of the mount points.
    case otherVolume
    case outsideRoot
    /// A picture that LightCraft draws itself, or a path that no file can have.
    case noPath
    /// An earlier run knew another file under its number.
    case otherFileBefore
}

/// An item of chidori, with what the takeover has to know about it.
struct FoundItem {
    static func columns(_ places: PhotoPlaces) -> String {
        """
        id, kind <> 'unsupported', file_size, width, height, capture_date, is_missing, other_name IS NOT NULL,
        folder_id IN (\(places.doubtfulFolderIDs.map(String.init).joined(separator: ", "))),
        color_label, rating
        """
    }

    let id: Int64
    /// Whether it can have keywords and be rejected.
    let isSupported: Bool
    let fileSize: Int64
    let width: Int64?
    let height: Int64?
    let captured: Int64?
    let isMissing: Bool
    /// The file itself.
    let hasSecondSpelling: Bool
    /// A folder above it has a second name.
    let isInDoubtfulFolder: Bool
    let label: Label?
    /// As in the catalog: -1 is rejected, 0 is none.
    let rating: Int8

    init(_ row: Row) {
        id = row[0]
        isSupported = row[1]
        fileSize = row[2]
        width = row[3]
        height = row[4]
        captured = (row[5] as Int64?).map(KnownFile.second)
        isMissing = row[6]
        hasSecondSpelling = row[7]
        isInDoubtfulFolder = row[8]
        label = (row[9] as String?).flatMap(Label.init)
        rating = row[10]
    }

    /// False only if both programs know the size in pixels and it differs. Either of them can have
    /// turned the photo.
    func canHavePixels(_ width: UInt32, _ height: UInt32) -> Bool {
        guard let ownWidth = self.width, let ownHeight = self.height, ownWidth > 0, ownHeight > 0, width > 0, height > 0
        else { return true }
        return (ownWidth, ownHeight) == (Int64(width), Int64(height)) || (ownHeight, ownWidth) == (Int64(width), Int64(height))
    }

    func canBeCaptured(at second: Int64?) -> Bool {
        guard let captured, let second else { return true }
        return captured == second
    }
}

/// What a photo of LightCraft brings to an item of chidori.
struct Claim {
    var item: FoundItem.ID
    let photoID: UInt64
    let fileSize: Int64
    /// Tells later whether the photo still has the same path.
    let pathCheck: UInt32
    /// The position in `Matches.keywordSets`.
    let keywords: Int32
    let label: Label?
    let isRejected: Bool
    let isCopy: Bool
    /// In "Recently Deleted".
    let isDeleted: Bool
    /// When LightCraft imported it, in seconds. `nil` for one that was only browsed.
    let imported: Int64?
    /// What no earlier run has decided about this photo.
    let aspects: Aspects
}

extension FoundItem {
    /// Only what `Gifts` needs, because there are millions.
    struct ID {
        let id: Int64
        let isSupported: Bool
        let isMissing: Bool
        let label: Label?
        let rating: Int8
    }

    var short: ID { ID(id: id, isSupported: isSupported, isMissing: isMissing, label: label, rating: rating) }
}

struct Matches {
    /// By item, and for each by the ID of the photo.
    var claims: [Claim] = []
    /// Millions of photos share some thousand combinations. The numbers are positions in the
    /// library's keywords, each once and in order.
    var keywordSets: [[Int]] = []
    var keywordPhotoCounts: [Int]
    var results: [PhotoResult: TakeoverReport.PhotoCount] = [:]
    /// Without the paths in chidori, which are looked up for all at once.
    var moved: [TakeoverReport.Moved] = []
    /// What the comparison of the smart collections needs, if there are any.
    var records: MatchedRecords?
    /// Knows the folders of all photos by now.
    var places: PhotoPlaces
    var starred = 0
    var picked = 0
    var deleted = 0
    var browsed = 0
    var copies = 0
    /// Of all photos in folders that LightCraft writes in another way, or that have a second name.
    var photosInRespelledFolders: [ExactText: Int] = [:]
}

/// Finds the photos of LightCraft in the catalog, by path, size and pixel size (#470, section 2).
///
/// It reads the library once, and once more if photos may have moved. `output` gets a row for each
/// photo that has something or wasn't found, for the report and for the check afterwards.
func matchPhotos(
    of library: LightCraftLibrary, in catalog: Database, places: PhotoPlaces, before: TakenBefore,
    includesMoved: Bool, writingTo output: Database
) throws -> Matches {
    var places = places
    var matches = Matches(keywordPhotoCounts: Array(repeating: 0, count: library.keywords.count), places: places)
    if library.albums.contains(where: { $0.rules != nil }) { matches.records = try MatchedRecords(library) }
    var setPositions: [[Int]: Int32] = [:]
    var lost: [LostPhoto] = []
    /// Items that have a photo of LightCraft at their own path, whether it fits or not.
    var occupied: Set<Int64> = []
    let atPath = try catalog.makeStatement(sql: """
        SELECT \(FoundItem.columns(places)) FROM media_items INDEXED BY idx_media_items_folder_name
        WHERE folder_id = ? AND canonical_name = ?
        """)
    let records = try RecordWriter(output)

    func finish(_ photo: LightCraftPhoto, _ result: PhotoResult, _ item: FoundItem?, _ claim: Claim) throws {
        let hasSomething = !photo.aspects.isEmpty
        matches.results[result, default: .init()].add(hasSomething)
        if hasSomething || photo.rating > 0 || (result != .found && result != .takenBefore) {
            try records.write(photo, result, itemID: item?.id)
        }
        guard let item, result == .found || result == .takenBefore || (result == .moved && includesMoved) else {
            matches.records?.uncompared.add(photo, result)
            return
        }
        var claim = claim
        claim.item = item.short
        matches.claims.append(claim)
        matches.records?.add(photo, itemID: item.id, movedOn: result == .moved ? photo.path.flatMap(places.volume) : nil)
    }

    try library.forEachPhoto { photo in
        // Foundation's functions for text leave objects behind, which only this gives back.
        try autoreleasepool {
            matches.count(photo)
            let set = Set(photo.keywords.compactMap(library.position)).sorted()
            for keyword in set { matches.keywordPhotoCounts[keyword] += 1 }
            let setPosition = setPositions[set] ?? {
                matches.keywordSets.append(set)
                setPositions[set] = Int32(matches.keywordSets.count - 1)
                return Int32(matches.keywordSets.count - 1)
            }()
            let pathCheck = Array((photo.path ?? "").utf8).withUnsafeBytes(crc32)
            let known = try before.photo(photo.id)
            let nobody = FoundItem.ID(id: 0, isSupported: false, isMissing: false, label: nil, rating: 0)
            let claim = Claim(
                item: nobody, photoID: photo.id, fileSize: Int64(clamping: photo.fileSize), pathCheck: pathCheck,
                keywords: setPosition, label: photo.label, isRejected: photo.flag == .reject, isCopy: photo.copyOf != nil, isDeleted: photo.isDeleted,
                imported: photo.isBrowsed ? nil : photo.imported,
                aspects: photo.aspects.subtracting(known?.aspects ?? []))

            guard let path = photo.path, let place = places.place(of: path) else {
                return try finish(photo, .noPath, nil, claim)
            }
            if let folder = place.respelledFolder { matches.photosInRespelledFolders[ExactText(text: folder), default: 0] += 1 }
            var items: [FoundItem] = []
            var isComplete = false
            var result: PhotoResult?
            switch place.folder {
            case .known(let id, let complete):
                items = try Row.fetchAll(atPath, arguments: [id, place.name]).map(FoundItem.init)
                isComplete = complete
            case .unknown(let isGone): isComplete = isGone
            case .secondSpelling: result = .secondSpelling
            case .outsideRoot: result = .outsideRoot
            case .otherVolume: result = .otherVolume
            case .unusable: result = .noPath
            }
            occupied.formUnion(items.lazy.map(\.id))
            var item: FoundItem?
            if let known, known.pathCheck != pathCheck || known.fileSize != claim.fileSize {
                result = .otherFileBefore
            } else if result == nil {
                (result, item) = match(photo, among: items)
            }
            if known != nil, result != .otherFileBefore, claim.aspects.isEmpty, !photo.aspects.isEmpty {
                return try finish(photo, .takenBefore, item, claim)
            }
            if let result, result != .otherSize || !isComplete { return try finish(photo, result, item, claim) }
            guard isComplete else { return try finish(photo, .notIndexed, nil, claim) }
            lost.append(LostPhoto(photo: photo, place: place, claim: claim, otherwise: result ?? .gone))
        }
    }

    let candidates = try MoveCandidates(for: lost, in: catalog, library, &places)
    for lost in lost {
        let (result, item) = candidates.match(lost, occupied: occupied)
        if let item, let path = lost.photo.path {
            matches.moved.append(.init(photoID: lost.photo.id, from: path, itemID: item.id))
        }
        try finish(lost.photo, result, item, lost.claim)
    }
    matches.places = places
    matches.claims.sort { ($0.item.id, $0.photoID) < ($1.item.id, $1.photoID) }
    return matches
}

/// Chooses among the items that have a photo's path. `nil` if there are none.
///
/// The present one comes first. A missing one keeps what was given to its old photo, so it is the
/// right one if only that photo fits.
private func match(_ photo: LightCraftPhoto, among items: [FoundItem]) -> (PhotoResult?, FoundItem?) {
    guard photo.fileSize > 0, let size = Int64(exactly: photo.fileSize) else { return (.unknownSize, nil) }
    guard !items.isEmpty else { return (nil, nil) }
    guard !items.contains(where: \.hasSecondSpelling) else { return (.secondSpelling, nil) }
    let sameSize = items.filter { $0.fileSize == size }
    if let present = sameSize.first(where: { !$0.isMissing }) {
        return present.canHavePixels(photo.width, photo.height) ? (.found, present) : (.otherPixels, nil)
    }
    guard !sameSize.isEmpty else { return (.otherSize, nil) }
    let fitting = sameSize.filter { $0.canHavePixels(photo.width, photo.height) }
    return switch fitting.count {
    case 0: (.otherPixels, nil)
    case 1: (.found, fitting[0])
    default: (.severalMissing, nil)
    }
}

/// A photo that isn't at its path, although chidori knows everything there.
private struct LostPhoto {
    let photo: LightCraftPhoto
    let place: PhotoPlaces.Place
    let claim: Claim
    /// What it is if it isn't found elsewhere.
    let otherwise: PhotoResult

    var key: NameAndSize { NameAndSize(name: place.name, size: claim.fileSize) }
}

private struct NameAndSize: Hashable {
    let name: String
    let size: Int64
}

/// All photos of both programs that have the name and the size of a lost one.
private struct MoveCandidates {
    /// A record of LightCraft, at any place.
    private struct Record {
        let folderKey: String
        let width: UInt32
        let height: UInt32
        let captured: Int64?
    }

    private var items: [NameAndSize: [FoundItem]] = [:]
    /// With the size 0 for those whose size LightCraft doesn't know. They can be any photo of that name.
    private var records: [NameAndSize: [Record]] = [:]

    init(for lost: [LostPhoto], in catalog: Database, _ library: LightCraftLibrary, _ places: inout PhotoPlaces) throws {
        guard !lost.isEmpty else { return }
        let wanted = Set(lost.map(\.key))
        let sizes = Set(wanted.map(\.size))
        // One look at each photo. The index of the sizes would need a look for each lost photo at all
        // that have its size, and hundreds of thousands can have the same.
        let rows = try Row.fetchCursor(catalog, sql: "SELECT \(FoundItem.columns(places)), canonical_name FROM media_items")
        while let row = try rows.next() {
            guard sizes.contains(row[2]) else { continue }
            let key = NameAndSize(name: row[11], size: row[2])
            if wanted.contains(key) { items[key, default: []].append(FoundItem(row)) }
        }
        guard !items.isEmpty else { return }
        let names = Set(items.keys.map(\.name))
        try library.forEachPhoto { photo in
            autoreleasepool {
                guard let size = Int64(exactly: photo.fileSize), size == 0 || sizes.contains(size),
                      let place = photo.path.flatMap({ places.place(of: $0) }) else { return }
                let key = NameAndSize(name: place.name, size: size)
                guard size == 0 ? names.contains(key.name) : items[key] != nil else { return }
                records[key, default: []].append(Record(
                    folderKey: place.folderKey, width: photo.width, height: photo.height,
                    captured: secondsOfCapture(photo.captured)))
            }
        }
    }

    func match(_ lost: LostPhoto, occupied: Set<Int64>) -> (PhotoResult, FoundItem?) {
        let captured = secondsOfCapture(lost.photo.captured)
        let fitting = (items[lost.key] ?? []).filter {
            $0.canHavePixels(lost.photo.width, lost.photo.height) && $0.canBeCaptured(at: captured)
        }
        guard let item = fitting.first else { return (lost.otherwise, nil) }
        // Virtual copies have the same path, and are the same photo.
        let others = [lost.key, NameAndSize(name: lost.key.name, size: 0)].flatMap { records[$0] ?? [] }
        let isAnother = others.contains {
            $0.folderKey != lost.place.folderKey && item.canHavePixels($0.width, $0.height) && item.canBeCaptured(at: $0.captured)
        }
        guard fitting.count == 1, !occupied.contains(item.id), !item.hasSecondSpelling, !item.isInDoubtfulFolder, !isAnother else {
            return (.ambiguous, nil)
        }
        return (.moved, item)
    }
}

extension LightCraftPhoto {
    var aspects: Aspects {
        var aspects: Aspects = []
        if !keywords.isEmpty { aspects.insert(.keywords) }
        if label != nil { aspects.insert(.label) }
        if flag == .reject { aspects.insert(.rejection) }
        return aspects
    }
}

private extension Matches {
    mutating func count(_ photo: LightCraftPhoto) {
        if photo.rating > 0 { starred += 1 }
        if photo.flag == .pick { picked += 1 }
        if photo.isDeleted { deleted += 1 }
        if photo.isBrowsed { browsed += 1 }
        if photo.copyOf != nil { copies += 1 }
    }
}

/// Writes `photos.sqlite`.
private struct RecordWriter {
    private let insert: Statement

    init(_ db: Database) throws {
        try db.execute(sql: """
            CREATE TABLE photos (
                photo_id INTEGER PRIMARY KEY, path TEXT, result TEXT NOT NULL, item_id INTEGER,
                keyword_count INTEGER NOT NULL, label TEXT, is_rejected INTEGER NOT NULL, stars INTEGER NOT NULL
            ) STRICT
            """)
        insert = try db.makeStatement(sql: "INSERT INTO photos VALUES (?, ?, ?, ?, ?, ?, ?, ?)")
    }

    func write(_ photo: LightCraftPhoto, _ result: PhotoResult, itemID: Int64?) throws {
        try insert.execute(arguments: [
            Int64(bitPattern: photo.id), photo.path, result.rawValue, itemID, photo.keywords.count, photo.label?.rawValue,
            photo.flag == .reject, photo.rating,
        ])
    }
}
