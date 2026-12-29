import ChidoriDomain

/// What a library load began with. The user and other loads go on while it reads, so `AppModel`
/// compares this with how things are once the answer is there.
struct LoadBasis {
    /// Goes up with every load.
    let loadGeneration: Int
    /// The folder or smart collection that the user chose last.
    let requested: PhotoSource?
    /// Goes up whenever something opens, also if it is the same folder again.
    let selectionGeneration: Int
    /// Goes up with every other order.
    let sortRevision: Int
    let folderList: FolderList

    /// How much of an answer still counts.
    enum Answer: Equatable {
        /// Nothing. A newer load has begun, and takes over what this one was to refresh.
        case nothing
        /// Nothing, but the load has to begin again. Its photos are in an order that the user just
        /// changed, or its folder list may lack a label that he just set. A later check finds
        /// nothing new, so it wouldn't bring back what this load had to show.
        case startOver
        /// All but the photos, because the user opened something else.
        case withoutPhotos
        case all
    }

    func answer(now: LoadBasis, hasFolderList: Bool) -> Answer {
        guard loadGeneration == now.loadGeneration else {
            return .nothing
        }
        guard sortRevision == now.sortRevision, !hasFolderList || folderList === now.folderList else {
            return .startOver
        }
        return requested == now.requested && selectionGeneration == now.selectionGeneration ? .all : .withoutPhotos
    }
}
