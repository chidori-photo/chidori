import ChidoriServices

/// The numbers of photos and videos in the folder tree and in the Keyword List.
extension AppModel {
    /// Counts again, because the catalog may have changed. The numbers from before stay until
    /// the new ones are there.
    func updatePhotoCounts() {
        updateKeywordCounts()
        guard let count = environment?.countPhotosInFolders else {
            return
        }
        // After an error nothing is known anymore.
        folderCounting.update { (try? await count.execute()) ?? [:] } show: { [weak self] counts in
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

    /// Says which smart collections may be counted now.
    func updateCollectionCounting() {}

    private var showsKeywordList: Bool { showsRightPanel && expandsKeywordList }
}
