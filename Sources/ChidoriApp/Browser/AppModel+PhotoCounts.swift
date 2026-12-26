import ChidoriServices

/// The numbers of photos and videos in the folder tree.
extension AppModel {
    /// Counts again, because the catalog may have changed. The numbers from before stay until
    /// the new ones are there.
    ///
    /// While indexing runs, it does nothing if it counted less than `folderListInterval` ago:
    /// the next progress poll asks again, and so does the end of the job.
    func updatePhotoCounts() {
        guard let countPhotosInFolders = environment?.countPhotosInFolders else {
            return
        }
        if isIndexing, let photoCountsReadAt,
           photoCountTask != nil || ContinuousClock.now - photoCountsReadAt < folderListInterval {
            return
        }
        // What it read may be out of date by now.
        photoCountTask?.cancel()
        photoCountsReadAt = .now
        photoCountTask = Task(priority: .utility) { [weak self] in
            let counts = try? await countPhotosInFolders.execute()
            // Checked right before they are shown. A canceled one has a newer one after it.
            guard let self, !Task.isCancelled else {
                return
            }
            photoCountTask = nil
            // After an error nothing is known anymore. Setting equal ones would still update
            // the sidebar.
            if photoCounts != counts ?? [:] {
                photoCounts = counts ?? [:]
            }
        }
    }
}
