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
/// - **as long as no photo has left its place since.** The missing one can have been in a place that
///   wasn't looked up yet, and have moved on to one that was.
///
/// What nobody notices is a photo from a place that chidori doesn't know, in the place of one that was
/// looked up. So nothing is kept for longer than one check needs it: it is forgotten once matching
/// finishes, when a check of all folders or an index job begins, and when the volume is lost.
///
/// Within a round, all answers count, however old, as they always have. A photo that leaves its place
/// is noted by everything that notices it, also outside of matching (`notePhotoLeft`).
struct RememberedLookups {
    private struct Lookup {
        let fingerprint: ContentFingerprint?
        /// Whether the file was read, and not only its size and time compared.
        let readsFingerprint: Bool
        let round: Int
    }

    private struct NewItems {
        var ids: Set<Int64> = []
        /// The round that saw the last of them for the first time.
        var round = 0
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
        newItems[fingerprint] = known
    }

    /// Notes that a photo isn't in its place anymore, or that another one is there.
    mutating func notePhotoLeft() {
        lastDeparture = round
    }

    /// Remembers that the photo of an item is still in its place.
    mutating func remember(_ item: MediaItem, readingFingerprint: Bool) {
        lookups[item.id] = Lookup(
            fingerprint: item.contentFingerprint, readsFingerprint: readingFingerprint, round: round
        )
    }

    /// The items that earlier rounds have looked up and this one hasn't.
    var placesNotLookedUpInThisRound: [Int64] {
        lookups.filter { $0.value.round < round }.keys.sorted()
    }

    /// The earlier round that looked up an item, or nil if it has to be looked up again: a new photo like
    /// it is known only since then, and could be this one.
    func roundOfEarlierLookup(of item: MediaItem, readingFingerprint: Bool) -> Int? {
        guard let lookup = lookups[item.id], lookup.fingerprint == item.contentFingerprint,
              lookup.readsFingerprint || !readingFingerprint,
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

    /// Forgets everything. A round that is under way goes on, but can't use what earlier ones looked up.
    mutating func forget() {
        lookups = [:]
        newItems = [:]
        lastSize = 0
        lastDeparture = round
    }

    /// Lets the next rounds look up all the same places again.
    mutating func demandNewLookups() {
        // Before the first round, so it is too old for everything.
        lookups = lookups.mapValues {
            Lookup(fingerprint: $0.fingerprint, readsFingerprint: $0.readsFingerprint, round: 0)
        }
    }
}
