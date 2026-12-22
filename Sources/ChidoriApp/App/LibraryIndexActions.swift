import ChidoriDomain

/// One way to start index work while no index job is active.
enum LibraryIndexAction: Hashable {
    case chooseFolders
    case indexRemaining
    case indexEverything
    case reindexEverything
    case checkForChanges
}

/// Which index actions the window offers, and which one it suggests.
struct LibraryIndexActions: Equatable {
    let primary: LibraryIndexAction
    let more: [LibraryIndexAction]

    init(coverage: IndexCoverage) {
        primary = .indexEverything
        more = [.chooseFolders]
    }
}

extension LibraryIndexAction {
    var title: String {
        ""
    }

    /// Whether to ask first, because the action may read the whole library.
    var needsConfirmation: Bool {
        false
    }
}
