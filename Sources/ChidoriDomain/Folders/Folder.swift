/// A directory in the root-folder tree with its coverage state (decision 0015).
///
/// Its methods change the index state, and only as the legal transition table in
/// `IndexState` allows (domain invariant D19). Why the folder failed, when it was
/// last checked and whether it is missing are facts next to that state (decision
/// 0017). Volume online/offline state is a separate concern.
public struct Folder: Hashable, Sendable {
    public let id: Int64
    public let volumeID: Int64
    public let parentID: Int64?
    public private(set) var path: RelativePath
    public private(set) var indexState: IndexState
    public private(set) var colorLabel: Label?
    /// When indexing last finished the folder, in milliseconds since the Unix
    /// epoch. Nil means that it was never completely indexed.
    public private(set) var lastCheckedAt: Int64?
    /// The folder's own modification time on the NAS when a check of all folders last listed it and had
    /// nothing left to decide there, in milliseconds since the Unix epoch. As long as the folder still
    /// says the same, such a check needn't list it (`FolderLook`). Nil means that it has to.
    ///
    /// Only an `indexed` folder has one, so whatever makes it another one also has it listed.
    public private(set) var listedModifiedAt: Int64?
    /// Why the last attempt to read the folder failed, or nil if it didn't.
    public private(set) var failure: FolderFailure?
    /// Whether the folder is gone from the NAS. Then everything inside it is
    /// missing too.
    public private(set) var isMissing: Bool
    /// A second name for this folder in its parent's last listing, which is
    /// another spelling of the same name, differing only by case or Unicode form.
    /// Nil if there was just one, and always nil while the folder is missing.
    public private(set) var otherName: String?
    /// Whether the user wants this folder indexed, because they chose it or a
    /// folder above it. chidori indexes chosen folders by itself until they were
    /// completely indexed once.
    public private(set) var isChosen: Bool
    /// Whether the folder's subfolders were ever listed. If not, nobody knows
    /// whether it has any, or whether the catalog has all of them.
    public private(set) var subfoldersKnown: Bool

    /// Throws `CatalogError.invalidFolder` for facts that contradict each other. The `CHECK`s on
    /// the catalog's table refuse the same ones, except an `indexed` folder that was never
    /// checked, IDs below 1 and a folder inside itself.
    ///
    /// Only a folder that isn't `indexing` or `indexed` can have a failure or be missing. The
    /// root folder has ID 1, is in no other one and is never missing.
    public init(
        id: Int64,
        volumeID: Int64,
        parentID: Int64?,
        path: RelativePath,
        indexState: IndexState,
        colorLabel: Label? = nil,
        lastCheckedAt: Int64? = nil,
        listedModifiedAt: Int64? = nil,
        failure: FolderFailure? = nil,
        isMissing: Bool = false,
        otherName: String? = nil,
        isChosen: Bool = false,
        subfoldersKnown: Bool = false
    ) throws {
        let canHaveAProblem = indexState == .notIndexed || indexState == .stale
        // A second name is only shown and compared, so one that doesn't fit is dropped, not refused:
        // with one such row in the catalog, no folder could be read. A missing folder has no listing
        // that could show one.
        let otherName = !isMissing && path.isAnotherSpelling(otherName) ? otherName : nil
        guard id > 0, volumeID > 0, parentID.map({ $0 > 0 && $0 != id }) ?? true,
              (parentID == nil) == (id == 1),
              canHaveAProblem || (failure == nil && !isMissing),
              indexState != .indexed || lastCheckedAt != nil,
              indexState == .indexed || listedModifiedAt == nil,
              !isMissing || parentID != nil else {
            throw CatalogError.invalidFolder
        }
        self.id = id
        self.volumeID = volumeID
        self.parentID = parentID
        self.path = path
        self.indexState = indexState
        self.colorLabel = colorLabel
        self.lastCheckedAt = lastCheckedAt
        self.listedModifiedAt = listedModifiedAt
        self.failure = failure
        self.isMissing = isMissing
        self.otherName = otherName
        self.isChosen = isChosen
        self.subfoldersKnown = subfoldersKnown
    }

    /// Applies a color label change; nil clears the label.
    public mutating func setColorLabel(_ label: Label?) {
        colorLabel = label
    }

    /// Whether a listing that shows `path` and `otherName` would change nothing
    /// about this folder's names. Unlike `==`, it tells Unicode forms apart.
    public func isListed(as path: RelativePath, otherName: String?) -> Bool {
        self.path.hasSameDisplaySpelling(as: path)
            && RelativePath.isSameSpelling(self.otherName, otherName)
    }

    /// Takes over the folder's names from a listing of its parent. The path may
    /// only be spelled differently; another path would be another folder.
    public mutating func updateNames(path: RelativePath, otherName: String?) throws {
        guard path.canonicalKey == self.path.canonicalKey, path.isAnotherSpelling(otherName) else {
            throw CatalogError.invalidFolder
        }
        self.path = path
        self.otherName = otherName
    }

    /// Takes over the name that the folder got outside chidori, within the folder it is in.
    ///
    /// A name that differs only by case or Unicode form isn't a new one (`updateNames`). The next check has
    /// to list the folder once, whatever its time says: what was missing in it may be there.
    /// - Throws: `CatalogError.invalidFolder` for the root folder, the same name and another place.
    public mutating func takeNewName(_ path: RelativePath) throws {
        guard !isRoot, path.canonicalKey != self.path.canonicalKey, path.isInSameFolder(as: self.path) else {
            throw CatalogError.invalidFolder
        }
        self.path = path
        otherName = nil
        listedModifiedAt = nil
    }

    /// The folder name shown in the UI: the last component of its path.
    public var displayName: String {
        path.lastComponent
    }

    /// Whether this folder is the catalog's single root folder.
    public var isRoot: Bool {
        parentID == nil
    }

    /// Starts indexing the folder, and forgets why it failed before.
    /// - Throws: `CatalogError.folderMissing` for a missing folder.
    public mutating func startIndexing() throws {
        try transitionIndexState(to: .indexing)
    }

    /// Records that the folder may have changed since it was read.
    public mutating func markStale() throws {
        try transitionIndexState(to: .stale)
    }

    /// Applies a legal index-state transition. Starting or finishing indexing
    /// also clears an earlier failure.
    ///
    /// It is private, because `indexed` also needs the time of the check.
    /// - Throws: `CatalogError.invalidIndexTransition` when the transition is
    ///   not allowed, and `CatalogError.folderMissing` when a missing folder
    ///   would be `indexing` or `indexed`. The folder doesn't change then.
    private mutating func transitionIndexState(to next: IndexState) throws {
        guard indexState.canTransition(to: next) else {
            throw CatalogError.invalidIndexTransition(from: indexState, to: next)
        }
        if next == .indexing || next == .indexed {
            guard !isMissing else {
                throw CatalogError.folderMissing(id)
            }
            failure = nil
        }
        // An index job reads no twins, and in other states the folder has to be read anyway.
        listedModifiedAt = nil
        indexState = next
    }

    /// Records that indexing finished the folder at `time`.
    public mutating func finishIndexing(at time: Int64) throws {
        try transitionIndexState(to: .indexed)
        lastCheckedAt = time
        subfoldersKnown = true
    }

    /// Records that a scheduled rescan finished the folder at `time`.
    ///
    /// An indexed folder stays indexed and only its check time moves forward.
    /// A stale folder becomes indexed again. Other states haven't been
    /// completely indexed before and can only be changed by an index job.
    ///
    /// - Parameter modifiedAt: The new `listedModifiedAt`.
    public mutating func recordRescan(at time: Int64, listedModifiedAt modifiedAt: Int64?) throws {
        switch indexState {
        case .indexed:
            lastCheckedAt = time
            subfoldersKnown = true
        case .stale:
            try finishIndexing(at: time)
        case .notIndexed, .indexing:
            throw CatalogError.invalidIndexTransition(from: indexState, to: .indexed)
        }
        listedModifiedAt = modifiedAt
    }

    /// Applies the stop rule: indexing ended before it finished the folder.
    ///
    /// The folder becomes `stale` if there is something to show for it, or else
    /// goes back to `notIndexed`, so a folder that was never indexed doesn't
    /// look as if it had been.
    /// - Parameter hasItems: Whether the catalog has any item in this folder.
    public mutating func stopIndexing(hasItems: Bool) throws {
        try transitionIndexState(to: hasItems || lastCheckedAt != nil ? .stale : .notIndexed)
    }

    /// Records that the folder is gone from the NAS. It is no longer `indexed`,
    /// because its items need another look when it comes back, and indexing it
    /// stops.
    /// - Parameter hasItems: Whether the catalog has any item in this folder.
    /// - Throws: `CatalogError.invalidFolder` for the root folder. If that can't
    ///   be found, something is wrong with the volume.
    public mutating func markMissing(hasItems: Bool) throws {
        guard !isRoot else {
            throw CatalogError.invalidFolder
        }
        switch indexState {
        case .indexed:
            try markStale()
        case .indexing:
            try stopIndexing(hasItems: hasItems)
        case .notIndexed, .stale:
            break
        }
        isMissing = true
        otherName = nil
        subfoldersKnown = false
    }

    /// Makes sure that a photo or folder directly inside this one can be present. A
    /// missing folder takes everything inside it along (D5), so it has to be found again
    /// before anything in it. Whoever saves something as present asks this first.
    /// - Throws: `CatalogError.folderMissing` for a missing folder.
    public func checkContentsCanBePresent() throws {
        guard !isMissing else {
            throw CatalogError.folderMissing(id)
        }
    }

    /// Records that the folder is on the NAS, also if it was missing. The one it is in has to be
    /// there too (`checkContentsCanBePresent`).
    ///
    /// It keeps its state, so finding it never resets it. But an index job also indexes a folder
    /// that came back or was only listed before, unless it failed.
    public mutating func markFound(by finder: FolderFinder) throws {
        let cameBack = isMissing
        isMissing = false
        if finder == .indexJob, cameBack || indexState == .notIndexed, failure == nil {
            try startIndexing()
        }
    }

    /// Records that the user wants this folder indexed.
    public mutating func choose() {
        isChosen = true
    }

    /// Records that the user abandoned indexing this folder. If it was never
    /// completely indexed, it is no longer chosen, so chidori doesn't start
    /// again by itself.
    public mutating func abandonIndexing() {
        if lastCheckedAt == nil {
            isChosen = false
        }
    }

    /// Whether the user wants this folder indexed and that was never finished.
    public var needsFirstIndexing: Bool {
        isChosen && wasNeverFinished
    }

    /// Whether indexing never got to the end of the folder.
    public var wasNeverFinished: Bool {
        lastCheckedAt == nil
    }

    /// Whether a rescan may read the folder. One that was never completely indexed is always
    /// left to an index job, so a rescan never indexes anything the user didn't choose.
    public var canBeRescanned: Bool {
        !isMissing && !wasNeverFinished && (indexState == .indexed || indexState == .stale)
    }

    /// Whether the folder isn't indexed and the user can change that by choosing it. That
    /// doesn't help if it couldn't be read, and one that waits for a job is chosen already.
    /// One that may have changed is checked without being chosen again.
    public var isLeftToChoose: Bool {
        !isRoot && !isMissing && failure == nil && wasNeverFinished && indexState != .indexing
    }

    /// Records that the folder's subfolders were listed.
    /// - Throws: `CatalogError.invalidFolder` for a missing folder.
    public mutating func markSubfoldersKnown() throws {
        guard !isMissing else {
            throw CatalogError.invalidFolder
        }
        subfoldersKnown = true
    }

    /// Records that the folder may have got subfolders that nobody listed yet.
    public mutating func forgetSubfolders() {
        subfoldersKnown = false
    }

    /// Whether expanding the folder in the tree lists it on the NAS. An indexed
    /// folder is checked by rescans instead, and a missing one can't be read.
    public var isListedWhenExpanded: Bool {
        !isMissing && !(subfoldersKnown && indexState == .indexed)
    }

    /// Whether the tree offers to expand the folder although no subfolder is
    /// known. Listing a folder makes the ones inside it expandable again. The root
    /// folder is inside none, so it always is until it is indexed.
    public var mayHaveMoreSubfolders: Bool {
        !isMissing && (!subfoldersKnown || (isRoot && isListedWhenExpanded))
    }

    /// Records why indexing couldn't read the folder and stops indexing it.
    public mutating func failIndexing(_ failure: FolderFailure, hasItems: Bool) throws {
        try stopIndexing(hasItems: hasItems)
        self.failure = failure
    }
}
