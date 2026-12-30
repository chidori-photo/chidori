import ChidoriDomain
import ChidoriServices

/// Whether the Statistics window can read the library yet.
enum StatisticsAvailability: Equatable {
    case waitingForLibrary
    case noLibrary
    case ready
}

/// Why a folder or keyword of a bar can't be shown in the library's window.
enum StatisticsTargetProblem: Equatable {
    case noLibrary
    case folderGone
    case keywordGone

    var userMessage: String {
        switch self {
        case .noLibrary: "The library isn't open."
        case .folderGone: "That folder is no longer in the library."
        case .keywordGone: "That keyword is no longer in the library."
        }
    }
}

extension AppModel {
    /// Reads what the Statistics window shows. Nil while the catalog is opening or failed.
    var statisticsService: GetStatistics? {
        environment?.getStatistics
    }

    var statisticsAvailability: StatisticsAvailability {
        switch (phase, libraryState) {
        case (.opening, _), (.ready, .loading):
            return .waitingForLibrary
        case (.ready, .ready):
            return .ready
        case (.failed, _), (.ready, .noRootFolder), (.ready, .failed):
            return .noLibrary
        }
    }

    /// Opens the folder of a bar in the library's window, which comes to the front.
    ///
    /// - Parameter showWindow: Also opens the window if it was closed (`LibraryAppDelegate.showWindow`).
    /// - Returns: Nil if the folder is there.
    func showStatisticsFolder(_ folderID: Int64, showWindow: () -> Void) -> StatisticsTargetProblem? {
        guard hasLibrary else { return .noLibrary }
        guard folderList.known([folderID]).first != nil else { return .folderGone }
        showWindow()
        if selectedSource != .folder(folderID) {
            Task { await selectFolder(folderID) }
        }
        return nil
    }

    /// Brings up the Keyword List on a keyword of a bar. Until clicking a keyword shows its
    /// photos wherever they are (#1000), this is where a keyword opens.
    ///
    /// - Parameter showWindow: Also opens the window if it was closed (`LibraryAppDelegate.showWindow`).
    /// - Returns: Nil if the keyword is there.
    func showStatisticsKeyword(_ keywordID: Int64, showWindow: () -> Void) -> StatisticsTargetProblem? {
        guard hasLibrary else { return .noLibrary }
        if let tree = keywordTree, tree.keyword(id: keywordID) == nil {
            return .keywordGone
        }
        showWindow()
        showsRightPanel = true
        expandsKeywordList = true
        if keywordTree?.keyword(id: keywordID) != nil {
            highlightStatisticsKeyword(keywordID)
        } else {
            Task {
                await readKeywordTree()
                guard keywordTree?.keyword(id: keywordID) != nil else {
                    return
                }
                highlightStatisticsKeyword(keywordID)
            }
        }
        return nil
    }

    private func highlightStatisticsKeyword(_ keywordID: Int64) {
        keywordList.showRow(of: keywordID)
        guard keywordList.rows.contains(where: { $0.keywordID == keywordID }) else {
            return
        }
        keywordList.highlighted = keywordID
        keywordList.highlightRequest += 1
    }
}
