import Observation
import ChidoriDomain

/// The filter of the open folder and what its bar shows.
///
/// What the filter finds isn't here: `OpenFolderContents` has it, so that the photos and
/// the filter they belong to always change together. A class of its own keeps these
/// properties together, because an extension of `AppModel` can't store any.
@MainActor
@Observable
final class FilterState {
    /// Whether the user wants the bar. Hiding it leaves the filter on, as in Lightroom.
    var showsBar = false
    /// What the user chose. The photos follow once they are found. Only
    /// `AppModel.setFilter` and what ends a filter change it.
    var chosen = MediaFilter() {
        didSet {
            if chosen != oldValue {
                dismissedWarnings = []
            }
        }
    }
    /// The folders in which the user dismissed that this filter can't find everything yet.
    var dismissedWarnings: Set<Int64> = []
    /// Whether the list for choosing keywords is open.
    var isChoosingKeywords = false
    /// All keywords, for the names and the suggestions. Typing never asks the catalog.
    var keywords: KeywordTree?
    var couldNotReadKeywords = false
    /// A filter whose photos couldn't be found, until the user dismisses the message.
    var failed: MediaFilter?
    /// Counts the messages about that, so that the same one is news again after another try.
    var failureCount = 0

    /// The search that is running. When it ends, it starts the next one if `request` went
    /// up meanwhile.
    @ObservationIgnored var search: Task<Void, Never>?
    /// Goes up whenever the photos have to be looked for again.
    @ObservationIgnored var request = 0
    /// The newest request that the view shows the answer to.
    @ObservationIgnored var answer = 0
    /// Whether the next answer leaves out photos in view that no longer fit, and brings those that
    /// fit by now. Only the user asks for that. Otherwise it only brings photos that are new here.
    @ObservationIgnored var showsOnlyWhatFits = false
    /// Whether the search that failed would have done that.
    @ObservationIgnored var failedShowsOnlyWhatFits = false
    /// Whether the user chose another order, or the photos of other folders, and hasn't got them yet.
    /// The next answer then shows them, whoever asks for it.
    @ObservationIgnored var isNewOrderMissing = false
    /// Whether the user chose to try again after a message, and waits to be told what came of it.
    @ObservationIgnored var isRetry = false
    /// How many changes to photos weren't done yet when the user asked for that. The search may
    /// have been too early to know them.
    @ObservationIgnored var earlierChangeCount = 0
    /// How many changes were known then (`PhotoComparison.changeCount`).
    @ObservationIgnored var knownChangeCount = 0
    /// All photos that the ones in view were chosen from, or nil without a filter. What isn't among
    /// them is new when a refresh finds it.
    @ObservationIgnored var searched: MediaIDSnapshot?
    /// The sort change that the photos to look through include. Once a refresh has brought
    /// another one, the next refreshes don't restart the search for it.
    @ObservationIgnored var sortRevision = 0
    /// What refreshes took from `AppModel.selectionReplacements` for the next answer.
    @ObservationIgnored var replacements: [Int64: Int64] = [:]
    /// The highest ID among all photos that the ones in view were found among. A photo up to it
    /// isn't new if it fits the filter later (`NewPhotosAbove`).
    @ObservationIgnored var highestID: Int64 = 0
    /// For tests: what the user does while the photos found are being placed.
    @ObservationIgnored var whilePlacing: (() -> Void)?

    // MARK: - What the row above the photos says

    /// The filter to name while the bar is hidden. After Clear Filter, that is still the
    /// one in view until all photos are there.
    ///
    /// - Parameter shown: The filter that the photos in view are the answer to.
    func named(over shown: MediaFilter) -> MediaFilter {
        chosen.isEmpty ? shown : chosen
    }

    /// Whether the row with the filter is there: the whole bar, or without it a line that says what
    /// is filtered. So nobody misses that a filter hides photos. Not in a smart collection, but the
    /// bar comes back in the next folder.
    ///
    /// - Parameter shown: As above, or nil if no photos are in view.
    func showsRow(over shown: MediaFilter?, inCollection: Bool) -> Bool {
        !inCollection && (showsBar || shown.map { !named(over: $0).isEmpty } == true)
    }
}

/// What a change to photos was about, for `AppModel.filterAfterChange`.
enum FilteredChange {
    case labels, ratings, keywords

    /// Whether other photos may fit this filter afterward.
    func matters(to filter: MediaFilter) -> Bool {
        switch self {
        case .labels: !filter.labels.isEmpty
        case .ratings: filter.rating != nil
        case .keywords: !filter.keywordIDs.isEmpty
        }
    }
}
