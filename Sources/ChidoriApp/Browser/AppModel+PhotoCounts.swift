import ChidoriServices

/// The numbers of photos and videos in the folder tree, in the Keyword List and in the list of
/// collections.
extension AppModel {
    /// Counts again, because the catalog may have changed. The numbers from before stay until
    /// the new ones are there.
    func updatePhotoCounts() {
        updateKeywordCounts()
        guard let count = environment?.countPhotosInFolders else {
            return
        }
        // After an error nothing is known anymore.
        folderTree.counting.update { (try? await count.execute()) ?? [:] } show: { [weak self] counts in
            // Equal numbers update no view: `@Observable` compares them.
            self?.photoCounts = counts
        }
    }

    /// The same for the Keyword List alone, because keywords have changed. While nobody can see
    /// it, nothing is counted, and the numbers from before are forgotten.
    func updateKeywordCounts() {
        guard showsKeywordList else {
            keywordCounting.stop()
            keywordList.photoCounts = [:]
            return
        }
        guard let count = environment?.countPhotosOfKeywords else {
            return
        }
        keywordCounting.update { (try? await count.execute()) ?? [:] } show: { [weak self] counts in
            self?.keywordList.photoCounts = counts
        }
    }

    /// Call it when the Keyword List may have been opened or closed. Opening it counts at once.
    /// Closing it keeps the numbers if they are up to date. The next change forgets them.
    func keywordListMayHaveOpenedOrClosed() {
        if !showsKeywordList, keywordCounting.isUpToDate {
            keywordCounting.stop()
        } else {
            updateKeywordCounts()
        }
    }

    /// Says which smart collections may be counted now. Call it when something of this has changed.
    ///
    /// What the user waits for goes first. So does indexing, but it can take days, so the photos in view
    /// are still counted: that takes a moment and not seconds. A change of labels, ratings or keywords
    /// ends no count, or steady labeling would hold up all numbers (`annotationsChanged`).
    func updateCollectionCounting() {
        let isHidden = isWindowClosed || isSidebarHidden == true || !sidebar.showsCollections
        collections.counts.scope = if isHidden || pendingOrder != nil {
            .none
        } else {
            isIndexing ? .open : .all
        }
    }

    private var showsKeywordList: Bool { showsRightPanel && expandsKeywordList }
}
