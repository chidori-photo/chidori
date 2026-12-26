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
        folderCounting.update { [weak self] in
            // After an error nothing is known anymore. Equal numbers update no view: `@Observable`
            // compares them.
            let counts = (try? await count.execute()) ?? [:]
            self?.photoCounts = counts
        }
    }

    /// The same for the Keyword List alone, because keywords have changed or the list was opened.
    /// While nobody can see it, nothing is counted.
    func updateKeywordCounts() {
        guard showsRightPanel, expandsKeywordList, let count = environment?.countPhotosOfKeywords else {
            return
        }
        keywordCounting.update { [weak self] in
            let counts = (try? await count.execute()) ?? [:]
            self?.keywordList.photoCounts = counts
        }
    }
}
