import ChidoriServices

/// The numbers of photos and videos in the folder tree.
extension AppModel {
    /// Counts again, because the catalog may have changed. The numbers from before stay until
    /// the new ones are there.
    ///
    /// The first count starts at once. While one runs, and in the pause after it, this only
    /// notes that another one has to follow. So however much changes, there is never more than
    /// one count at a time, and the last one begins after the last change.
    func updatePhotoCounts() {
        needsPhotoCount = true
        guard photoCountTask == nil else {
            return
        }
        // Holds the model only while it counts, not in the pause.
        photoCountTask = Task(priority: .utility) { [weak self, pauseBetweenPhotoCounts] in
            while await self?.countPhotosIfNeeded() == true {
                try? await pauseBetweenPhotoCounts()
            }
        }
    }

    /// Returns false if nothing has changed since the last count. The task ends then, and the
    /// next change starts another one.
    private func countPhotosIfNeeded() async -> Bool {
        guard needsPhotoCount, let countPhotosInFolders = environment?.countPhotosInFolders else {
            photoCountTask = nil
            return false
        }
        needsPhotoCount = false
        // After an error nothing is known anymore.
        let counts = (try? await countPhotosInFolders.execute()) ?? [:]
        // Setting equal ones would still update the sidebar.
        if photoCounts != counts {
            photoCounts = counts
        }
        return true
    }
}
