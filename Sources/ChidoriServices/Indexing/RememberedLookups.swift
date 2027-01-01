import ChidoriDomain

/// What matching has looked up on the NAS, for going on after an interruption (decision 0017, section 4).
///
/// Before a label, rating or keyword moves to a new photo, everything that may be somewhere else by now
/// was looked up. Then a second file with the same content is known, and the new one may be a copy. In a
/// large library that takes longer than the time between two opened folders. So the places where nothing
/// had changed are kept here. What had changed is in the catalog.
///
/// Such an answer gets old: the photo can have moved into that place since. So it counts only
///
/// - **for new photos that were known before it was given.** Then the label would have moved to the
///   same one, had the round not been interrupted;
/// - **before a label, rating or keyword moves, as long as no photo has left its place since**
///   (`isRecentEnough`). The missing one can have been in a place that wasn't looked up yet, and have moved
///   on to one that was.
///
/// Nothing asks for the second where a new photo only becomes an ordinary one. So if a labeled photo is deleted
/// after its lookup, its new copy can be compared by the old answer, and the label stays with the missing photo
/// (docs/decisions/0017-folder-states-and-missing-files.md#deleted-while-making-way).
///
/// What nobody notices is a photo from a place that chidori doesn't know, in the place of one that was
/// looked up. So nothing is kept for longer than one check needs it: it is forgotten once matching
/// finishes, when a check of all folders or an index job begins, and when the volume is lost.
///
/// Within a round, all answers count, however old, as they always have. A photo that leaves its place
/// is noted by everything that notices it, also outside of matching (`notePhotoLeft`).
///
/// It also knows when each of these things was found out. A folder's time can come from the Mac's cache, so
/// one that was asked too soon after that can still say what was so before (`timeUntilFoldersTell`).
struct RememberedLookups {
    private struct Lookup {
        let fingerprint: ContentFingerprint?
        /// Whether the file was read, and not only its size and time compared.
        let readsFingerprint: Bool
        /// Whether it stands only for what its folder said, and only until something can be decided about its
        /// size. A folder doesn't say that a photo was overwritten in place.
        var countsOnlyWhileSizeWaits = false
        var round: Int
    }

    private struct NewItems {
        var ids: Set<Int64> = []
        /// The round that saw the last of them for the first time.
        var round = 0
        /// When that was, by `CatalogClock.awakeTime`.
        var foundAt = Duration.zero
    }

    /// The largest size of those that were looked up together last. The next round begins after it.
    var lastSize: Int64 = 0
    private var round = 0
    /// By the ID of the present item whose photo was still in its place.
    private var lookups: [Int64: Lookup] = [:]
    /// IDs are never used again, so one that is gone does no harm here.
    private var newItems: [ContentFingerprint: NewItems] = [:]
    /// The round in which, or after which, a photo last left its place.
    private var lastDeparture = 0
    /// When that was noticed. It stays when everything else is forgotten.
    private var lastDepartureAt: Duration?
    /// When the first of those folders was asked whose word stands for lookups here, or nil if none does.
    private(set) var foldersAskedAt: Duration?
    /// The folders that were asked once more before a label moved.
    private var askedFolderIDs: Set<Int64> = []
    /// Those of them that have to be asked again, because their answers came too early for a match. A labeled
    /// photo that was found gone only after that can be in the place of any photo there.
    private(set) var foldersToAskAgain: Set<Int64> = []
    /// The photos that have still to be looked up in folders that said another time, by the folder's ID.
    private(set) var placesInChangedFolders: [Int64: [Int64]] = [:]
    /// Whether a folder's word stands for no lookup anymore. While photos keep leaving a folder, each one is
    /// news after the last answer, and no answer would ever be recent enough for a label to move.
    private(set) var looksUpInsteadOfBelieving = false
    private let clock: any CatalogClock

    init(clock: any CatalogClock) {
        self.clock = clock
    }

    mutating func beginRound() {
        round += 1
    }

    /// Notes new items with a fingerprint. Call it before looking up anything like them.
    mutating func note(newItemIDs ids: [Int64], like fingerprint: ContentFingerprint) {
        var known = newItems[fingerprint, default: NewItems()]
        let count = known.ids.count
        known.ids.formUnion(ids)
        guard known.ids.count > count else { return }
        known.round = round
        known.foundAt = clock.awakeTime()
        newItems[fingerprint] = known
    }

    /// Notes that a photo isn't in its place anymore, or that another one is there.
    mutating func notePhotoLeft() {
        lastDeparture = round
        lastDepartureAt = clock.awakeTime()
    }

    /// Remembers that the photo of an item is still in its place.
    ///
    /// - Parameters:
    ///   - askedAt: When its folder was asked, if only that says so.
    ///   - onlyWhileSizeWaits: Whether that is enough only as long as nothing can be decided about its size.
    mutating func remember(
        _ item: MediaItem, readingFingerprint: Bool, becauseFolderSaidSoAt askedAt: Duration? = nil,
        onlyWhileSizeWaits: Bool = false
    ) {
        if let askedAt { foldersAskedAt = min(foldersAskedAt ?? askedAt, askedAt) }
        lookups[item.id] = Lookup(
            fingerprint: item.contentFingerprint, readsFingerprint: readingFingerprint,
            countsOnlyWhileSizeWaits: onlyWhileSizeWaits, round: round
        )
    }

    /// The items that earlier rounds have looked up and this one hasn't.
    var placesNotLookedUpInThisRound: [Int64] {
        lookups.filter { $0.value.round < round }.keys.sorted()
    }

    /// The earlier round that looked up an item, or nil if it has to be looked up again: a new photo like
    /// it is known only since then, and could be this one. Or its size had to wait then and doesn't anymore.
    ///
    /// It doesn't ask whether a photo has left its place since, also not this one (`isRecentEnough`).
    func roundOfEarlierLookup(of item: MediaItem, readingFingerprint: Bool, sizeWaits: Bool) -> Int? {
        guard let lookup = lookups[item.id], lookup.fingerprint == item.contentFingerprint,
              lookup.readsFingerprint || !readingFingerprint,
              sizeWaits || !lookup.countsOnlyWhileSizeWaits,
              lookup.round < round else {
            return nil
        }
        let newSince = item.contentFingerprint.flatMap { newItems[$0]?.round } ?? 0
        guard lookup.round > newSince else { return nil }
        return lookup.round
    }

    /// Whether lookups since this round are enough to decide about new photos with a fingerprint.
    func isRecentEnough(_ oldestLookup: Int, for fingerprint: ContentFingerprint) -> Bool {
        oldestLookup > max(newItems[fingerprint]?.round ?? .max, lastDeparture)
    }

    /// The same for what folders have said since `askedAt`.
    func isRecentEnough(foldersAskedAt askedAt: Duration, for fingerprint: ContentFingerprint) -> Bool {
        lastNews(about: fingerprint) + FolderLook.longestCachedTime <= askedAt
    }

    /// Notes that a folder was asked once more, and which photos have to be looked up because of its answer.
    mutating func noteAsked(_ folderID: Int64, placesToLookUp ids: [Int64] = []) {
        askedFolderIDs.insert(folderID)
        foldersToAskAgain.remove(folderID)
        if !ids.isEmpty { placesInChangedFolders[folderID] = ids }
    }

    /// Notes that the first `count` photos that were left in a changed folder were looked up.
    mutating func noteLookedUp(_ count: Int, inChangedFolder folderID: Int64) {
        guard let ids = placesInChangedFolders[folderID] else { return }
        placesInChangedFolders[folderID] = ids.count > count ? Array(ids.dropFirst(count)) : nil
    }

    /// Has the next round ask the same folders again.
    ///
    /// - Parameter lookingUpInstead: Whether their word is to stand for no lookup from now on.
    mutating func demandNewAnswers(lookingUpInstead: Bool) {
        foldersToAskAgain = askedFolderIDs
        if lookingUpInstead { looksUpInsteadOfBelieving = true }
    }

    /// How long it takes until no folder can say a time anymore that is older than what is known about new
    /// photos with these fingerprints: that they are there, and that a photo left its place, which can be any
    /// of them. What is forgotten counts as just found.
    func timeUntilFoldersTell(about fingerprints: Set<ContentFingerprint>) -> Duration {
        guard let last = fingerprints.lazy.map(lastNews).max() else { return .zero }
        return last + FolderLook.longestCachedTime - clock.awakeTime()
    }

    private func lastNews(about fingerprint: ContentFingerprint) -> Duration {
        guard let foundAt = newItems[fingerprint]?.foundAt else { return clock.awakeTime() }
        return max(foundAt, lastDepartureAt ?? foundAt)
    }

    /// Forgets everything. A round that is under way goes on, but can't use what earlier ones looked up.
    mutating func forget() {
        lookups = [:]
        newItems = [:]
        lastSize = 0
        lastDeparture = round
        foldersAskedAt = nil
        askedFolderIDs = []
        foldersToAskAgain = []
        placesInChangedFolders = [:]
        looksUpInsteadOfBelieving = false
    }

    /// Lets the next rounds look up all the same places again.
    mutating func demandNewLookups() {
        // Before the first round, so it is too old for everything.
        for id in lookups.keys { lookups[id]?.round = 0 }
        foldersAskedAt = nil
    }
}
