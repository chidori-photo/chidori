/// Decides what undoing or redoing a change gives back, and which photos are left out and
/// why (decision 0021, section 4).
///
/// The catalog reads the items inside its transaction, asks here, and writes the answer.
/// Whatever else gets an undo asks here too, so that all of them leave out the same photos.
public struct UndoRule: Sendable {
    /// What the catalog knows about an item now.
    public struct Item: Equatable, Sendable {
        public let fileSize: Int64
        public let modifiedAt: Int64
        public let colorLabel: Label?
        public let rating: Rating
        /// `MediaItem.canGetKeywords`, which is the same for ratings. It only matters for
        /// counting: undo can put a keyword or rating back on any item.
        public let canGetKeywords: Bool

        public init(fileSize: Int64, modifiedAt: Int64, colorLabel: Label?, rating: Rating, canGetKeywords: Bool) {
            self.fileSize = fileSize
            self.modifiedAt = modifiedAt
            self.colorLabel = colorLabel
            self.rating = rating
            self.canGetKeywords = canGetKeywords
        }
    }

    /// Why a photo is left out.
    public enum Reason: Equatable, Sendable {
        /// Its item is gone from the catalog, for example because a match removed it.
        case itemIsGone
        /// Its file has another size or modification time by now.
        case anotherFile
        /// It has something else by now than what the change gave it.
        case changedSince
        /// A match brought it the same or another one since. The user gave that to the other
        /// item, which the change had nothing to do with.
        case broughtByMatch
        /// The keyword to give back is gone.
        case keywordIsGone
    }

    /// The answer for all photos of a change. One that has already what it had before is
    /// neither restored nor left out.
    public struct Answer<Photo: ChangedPhoto>: Sendable {
        /// What to write, in the order of the change.
        public fileprivate(set) var restored: [Photo] = []
        /// By item ID. A photo that gets only some of its keywords back is in both.
        public fileprivate(set) var leftOut: [Int64: Reason] = [:]
        /// How many of those can't get keywords or ratings. One whose item is gone isn't among them,
        /// because nobody knows what it was.
        public fileprivate(set) var leftOutOtherCount = 0
    }

    private let items: [Int64: Item]
    private let matches: MatchHistory

    /// - Parameter items: Those of the changed photos that are still in the catalog, by ID.
    public init(items: [Int64: Item], matches: MatchHistory) {
        self.items = items
        self.matches = matches
    }

    /// Each restored photo is the undo as a change of its own: it gets the label `after`.
    public func undo(_ change: ColorLabelChange) -> Answer<ColorLabelChange.Photo> {
        undo(change, now: \.colorLabel, isFromMatch: matches.broughtLabel)
    }

    /// The same for ratings.
    public func undo(_ change: RatingChange) -> Answer<RatingChange.Photo> {
        undo(change, now: \.rating, isFromMatch: matches.broughtRating)
    }

    /// `now` is the path to a property. Swift lets it be called like a function of the item.
    private func undo<Value>(
        _ change: ValueChange<Value>, now: (Item) -> Value, isFromMatch: (_ itemID: Int64, _ matchCount: Int) -> Bool
    ) -> Answer<ValueChange<Value>.Photo> {
        answer(for: change.photos) { photo, item in
            Self.decide(
                now: now(item), before: photo.before, after: photo.after,
                isFromMatch: isFromMatch(photo.itemID, change.matchCount),
                restored: .init(
                    itemID: photo.itemID, fileSize: photo.fileSize, modifiedAt: photo.modifiedAt,
                    before: photo.after, after: photo.before
                )
            )
        }
    }

    /// The same for folders, which need no file and get nothing from matches. So only their label counts.
    ///
    /// - Parameter labels: Those that the folders have now, by ID. One that is gone from the catalog isn't there.
    /// - Returns: The undo as a change of its own, and how many folders it leaves out.
    public static func undo(
        _ change: FolderLabelChange, now labels: [Int64: Label?]
    ) -> (restored: FolderLabelChange, leftOutCount: Int) {
        var restored: [FolderLabelChange.Folder] = []
        var leftOutCount = 0
        for folder in change.folders {
            guard let label = labels[folder.folderID] else {
                leftOutCount += 1
                continue
            }
            let answer = decide(
                now: label, before: folder.before, after: folder.after, isFromMatch: false,
                restored: FolderLabelChange.Folder(
                    folderID: folder.folderID, before: folder.after, after: folder.before))
            if let back = answer.restored { restored.append(back) }
            if answer.reason != nil { leftOutCount += 1 }
        }
        return (FolderLabelChange(folders: restored), leftOutCount)
    }

    /// Each restored photo has the keywords to take away, or to give back if the change took
    /// them away. Whether it still has them isn't asked, because the catalog notices that when
    /// it writes.
    ///
    /// - Parameter existing: The keywords that exist now, with those that the undo itself
    ///   brings back.
    public func undo(_ change: KeywordChange, existing: Set<Int64>) -> Answer<KeywordChange.Photo> {
        answer(for: change.photos) { photo, _ in
            func reason(_ keywordID: Int64) -> Reason? {
                switch change.kind {
                case .added:
                    matches.broughtKeyword(keywordID, toItem: photo.itemID, after: change.matchCount)
                        ? .broughtByMatch : nil
                case .removed:
                    existing.contains(keywordID) ? nil : .keywordIsGone
                }
            }
            // Nearly always there is none. Then the photo goes on sharing its list with others.
            guard let first = photo.keywordIDs.lazy.compactMap(reason).first else { return (photo, nil) }
            let rest = photo.keywordIDs.filter { reason($0) == nil }
            return (rest.isEmpty ? nil : .init(
                itemID: photo.itemID, fileSize: photo.fileSize, modifiedAt: photo.modifiedAt, keywordIDs: rest
            ), first)
        }
    }

    /// What holds for every kind of change. `decide` is only asked about photos that still
    /// have their file.
    private func answer<Photo>(
        for photos: [Photo], _ decide: (Photo, Item) -> (restored: Photo?, reason: Reason?)
    ) -> Answer<Photo> {
        var answer = Answer<Photo>()
        answer.restored.reserveCapacity(photos.count)
        for photo in photos {
            guard let item = items[photo.itemID] else {
                answer.leftOut[photo.itemID] = .itemIsGone
                continue
            }
            let (restored, reason) = photo.hasSameFile(size: item.fileSize, modifiedAt: item.modifiedAt)
                ? decide(photo, item) : (nil, .anotherFile)
            if let restored { answer.restored.append(restored) }
            if let reason {
                answer.leftOut[photo.itemID] = reason
                if !item.canGetKeywords { answer.leftOutOtherCount += 1 }
            }
        }
        return answer
    }

    /// For anything of which a photo or folder has only one, such as its label or rating.
    private static func decide<Value: Equatable, Photo>(
        now: Value, before: Value, after: Value, isFromMatch: Bool, restored: Photo
    ) -> (restored: Photo?, reason: Reason?) {
        if now == before { return (nil, nil) }
        // First, because a match can have brought another one too.
        if isFromMatch { return (nil, .broughtByMatch) }
        return now == after ? (restored, nil) : (nil, .changedSince)
    }
}
