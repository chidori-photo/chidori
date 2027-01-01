import ChidoriServices

/// What the library is busy with: the one thing that runs by itself in the window,
/// and what the check for changes is doing.
///
/// The flags that views and commands read are computed from this value. `allows(_:)`
/// is the one place that decides whether something may start. A check of all folders
/// or an opened folder makes way for user work, so it doesn't stop it from starting.
struct LibraryWork: Equatable, Sendable {
    /// Work that runs alone: nothing else that changes the library starts beside it.
    enum Activity: CaseIterable, Equatable, Sendable {
        case addingRootFolder
        case choosingIndexFolders
        case indexing
        case rescanningFolder
    }

    /// Work that wants to start.
    enum Start: CaseIterable, Equatable, Sendable {
        case addRootFolder
        case chooseIndexFolders
        case indexJob
        case checkOpenedFolder
        case checkAllFolders
        case checkChosenFolders
    }

    private(set) var activity: Activity?
    private(set) var check: ChangeChecks.Status = .idle

    var isAddingRootFolder: Bool { activity == .addingRootFolder }
    var isChoosingIndexFolders: Bool { activity == .choosingIndexFolders }
    var isIndexing: Bool { activity == .indexing }
    var isRescanning: Bool { activity == .rescanningFolder }
    /// Whether there is a check, also while it has made way for something else and waits to go on.
    var isCheckingFolders: Bool { check != .idle }
    /// Whether a check is running now and not only waiting to go on.
    var isScheduledRescanning: Bool { check == .running }

    /// Whether the NAS is being read for an index job, an opened folder or a check,
    /// but not while a check only waits.
    ///
    /// Nor while a check only reads photos. chidori does that by itself, for a day or more after a
    /// first index, and a symbol that turns all day says nothing anymore.
    ///
    /// - Parameter check: The check that there is, if any.
    func isWorking(on check: FolderCheck?) -> Bool {
        isIndexing || isRescanning || (isScheduledRescanning && check != .onlyReadingPhotos)
    }

    /// Whether macOS must be told that chidori is at work. That also holds while a
    /// check waits to go on.
    var keepsSystemAtWork: Bool { isIndexing || isRescanning || isCheckingFolders }

    /// Whether `start` may begin while this work runs.
    ///
    /// A check of all folders or an opened folder makes way for user work, so it
    /// doesn't block it. An opened-folder check may be asked while one runs, because
    /// the newest folder waits for the running one. A check of chosen folders waits
    /// for an index job or an opened folder; it can't start while the root folder is
    /// being added or folders are being chosen.
    func allows(_ start: Start) -> Bool {
        switch start {
        case .addRootFolder, .chooseIndexFolders, .indexJob, .checkAllFolders:
            return activity == nil
        case .checkOpenedFolder:
            return activity == nil || activity == .rescanningFolder
        case .checkChosenFolders:
            return activity != .addingRootFolder && activity != .choosingIndexFolders
        }
    }

    /// Starts `activity` if nothing else runs. Returns whether it began.
    @discardableResult
    mutating func begin(_ activity: Activity) -> Bool {
        guard self.activity == nil, allows(start(for: activity)) else {
            return false
        }
        self.activity = activity
        // Only an index job and an opened folder make a running check wait to go on.
        if check == .running, activity == .indexing || activity == .rescanningFolder {
            check = .waiting
        }
        return true
    }

    /// Ends `activity` if it is the one that runs.
    mutating func end(_ activity: Activity) {
        if self.activity == activity {
            self.activity = nil
        }
    }

    /// Shows what `ChangeChecks` says it is doing. A check can't run beside work that
    /// makes it wait; that work sets the check to waiting before it begins.
    mutating func updateCheck(_ status: ChangeChecks.Status) {
        if status == .running, let activity,
           activity == .indexing || activity == .rescanningFolder {
            return
        }
        check = status
    }

    private func start(for activity: Activity) -> Start {
        switch activity {
        case .addingRootFolder: .addRootFolder
        case .choosingIndexFolders: .chooseIndexFolders
        case .indexing: .indexJob
        case .rescanningFolder: .checkOpenedFolder
        }
    }
}
