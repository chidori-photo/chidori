import ChidoriDomain

/// The photos that got or lost keywords while the window was reading photos. What it read can be
/// from before that, and would show the wrong badges.
///
/// Reading all of these photos again would take long: deleting a keyword can change 300,000 at
/// once. So this only remembers them, for those few that turn up in what was read.
struct KeywordsChangedDuringLoad {
    /// What the newest change did to each photo.
    private var kinds: [Int64: KeywordChange.Kind] = [:]

    var isEmpty: Bool { kinds.isEmpty }

    /// - Parameter isLoading: Whether a read is running that may have begun before the change. If
    ///   none is, all that begin from now on find the change, and those before it too.
    mutating func note(_ change: KeywordChange, isLoading: Bool) {
        guard isLoading else {
            forgetAll()
            return
        }
        for photo in change.photos {
            kinds[photo.itemID] = change.kind
        }
    }

    mutating func forgetAll() {
        kinds.removeAll()
    }

    /// The photo as it is after the changes. Nil if it lost keywords, because it may have others:
    /// then it has to be read again, which its cell asks for as soon as it is in view.
    func updated(_ item: MediaItem) -> MediaItem? {
        switch kinds[item.id] {
        case nil: item
        case .added: item.withStoredKeywords(true)
        case .removed: nil
        }
    }
}
