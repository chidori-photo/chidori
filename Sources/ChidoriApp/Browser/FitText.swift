import ChidoriDomain

/// What the window and VoiceOver say about photos that no longer fit, or newly fit, the filter of
/// the open folder or the rules of the open smart collection. The same words for both.
enum FitText {
    static let update = "Update Photos"

    /// Beside the button.
    static func state(_ fit: PhotoFit) -> String {
        switch fit {
        case .allFit: "All photos fit, and no others do."
        case .differs(let changes): self.changes(changes)
        case .notCompared: "Finding out which photos fit."
        case .unknown: "Couldn't find out which photos fit."
        }
    }

    /// What Update would change.
    static func changes(_ changes: FitChanges) -> String {
        let (leaving, arriving) = (changes.leavingCount, changes.arrivingCount)
        let gone = leaving == 1 ? "1 photo no longer fits" : "\(leaving.formatted()) photos no longer fit"
        guard arriving > 0 else {
            return gone
        }
        guard leaving > 0 else {
            return arriving == 1 ? "1 new photo fits" : "\(arriving.formatted()) new photos fit"
        }
        return "\(gone), \(arriving == 1 ? "1 new one does" : "\(arriving.formatted()) new ones do")"
    }

    /// What VoiceOver says once they are there. Not "updated", as if the photos had been changed.
    static func updated(count: Int) -> String {
        "Showing what fits now, \(FilterText.photos(count))"
    }
}
