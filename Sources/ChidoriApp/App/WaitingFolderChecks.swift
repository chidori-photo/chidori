/// The checks of single folders that wait for the one that runs. There is one at a time.
struct WaitingFolderChecks {
    /// How long a folder isn't checked again because of a picture, in milliseconds. Otherwise a folder in
    /// which another program saves one photo after the other would be listed for each of them.
    static let pause: Int64 = 60_000

    /// The newest folder that the user opened. It comes first.
    var opened: OpenedFolderCheck?
    /// Whether one of those that are done found folders that may only have another name. A check has to find that
    /// out (`ChangeChecks.compareRenamedFolders`).
    var waitsForNewName = false
    /// The folders of pictures that showed another file than the catalog knows.
    private var ofPictures: [Int64] = []
    /// When the last check of a folder began because of a picture.
    private var lastStarts: [Int64: Int64] = [:]

    /// Adds the folder of such a picture. Returns false if it was checked for one a moment ago.
    ///
    /// - Parameter now: Milliseconds since the Unix epoch.
    mutating func addFolderOfPicture(_ folderID: Int64, at now: Int64) -> Bool {
        // Also if the clock was set back.
        if let last = lastStarts[folderID], abs(now - last) < Self.pause {
            return false
        }
        if !ofPictures.contains(folderID) {
            ofPictures.append(folderID)
        }
        return true
    }

    mutating func takeNext() -> OpenedFolderCheck? {
        if let next = opened {
            opened = nil
            return next
        }
        return ofPictures.first.map { OpenedFolderCheck(folderID: $0, isAutomatic: true, isForPicture: true) }
    }

    /// Call it when a check begins. It is also for the pictures that were seen in this folder before.
    mutating func begin(_ check: OpenedFolderCheck, at now: Int64) {
        ofPictures.removeAll { $0 == check.folderID }
        if check.isForPicture {
            lastStarts[check.folderID] = now
        }
    }
}
