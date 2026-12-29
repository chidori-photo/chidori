/// What happens to one file in a folder's listing (domain invariant D5, decision 0017).
///
/// Index jobs and checks for changes list, read and save. This value only decides, from what they
/// found: first what to read of the file, and then what comes of it. So every case can be tested
/// without a catalog or a NAS.
public struct FileDecision: Sendable {
    /// Whether a check reads the fingerprint.
    public enum FingerprintRead: Sendable {
        case no
        /// It can wait for another check, so it counts towards the limit of this one.
        case ifLimitAllows
        /// The labeled photo may not be the one in this place anymore. That can't wait, and it is rare.
        case required
    }

    /// What comes of a file once it was read.
    public struct Outcome: Sendable {
        /// The item that the file belongs to, or nil if it needs a new one.
        public let owner: MediaItem?
        /// The item that had this place until now, if it goes missing with its label or keywords.
        /// One without them takes over the file, or the catalog removes it.
        public let displaced: MediaItem?
        /// Whether another file was in this place until now, whatever happens to its item.
        public let isReplacement: Bool
        /// Whether the file is new, or another one than its owner was last seen with.
        public let isNewFile: Bool
        /// Whether anything changed that the user can see.
        public let isUpdated: Bool
        /// Whether a check has anything to save. An index job saves every file.
        public let isSaved: Bool
    }

    private let file: ListedFile
    /// The items with the file's name. At most one of them is present.
    private let sameName: [MediaItem]
    /// The item that the file seems to belong to as long as nothing was read, or nil if it looks new.
    private let known: MediaItem?
    /// Whether the file is the one that `known` was last seen with, as far as size and time tell.
    private let isKnownFile: Bool
    /// Whether the file may be another photo than that of `known`, although its size and time fit.
    ///
    /// Whether a present item has a twin is up to scheduled rescans, because they would
    /// read all of these again each time (`CatalogIndexer.findTwins`).
    private let isInDoubt: Bool

    /// - Parameter missingIDsWithTwins: Those missing items with a label or keywords that share their
    ///   size and time with another photo in the catalog.
    public init(about file: ListedFile, among sameName: [MediaItem], missingIDsWithTwins: Set<Int64>) {
        self.file = file
        self.sameName = sameName
        known = Self.owner(of: file, fingerprint: nil, among: sameName)
        isKnownFile = known.map(file.isFile) ?? false
        // As long as nothing was read, a labeled item is `known` only for a file with its size and time.
        isInDoubt = known.map {
            KnownFile($0).needsProof(
                ofFileModifiedAt: file.modifiedAt, hasTwin: missingIDsWithTwins.contains($0.id)
            )
        } ?? false
    }

    /// The present item with the file's name, whether or not the file is its.
    private var present: MediaItem? { sameName.first { !$0.isMissing } }

    /// Whether the present item still seems to have its file.
    private var isUnchanged: Bool { isKnownFile && known?.isMissing == false }

    // MARK: - What to read

    /// Whether only a fingerprint can tell if a labeled photo is still there, or back.
    /// Without one of its own, nothing is known about it.
    public var needsFingerprint: Bool {
        known == nil ? present?.contentFingerprint != nil : isInDoubt
    }

    /// Whether a check reads the details of the photo or video. An index job reads all of them.
    ///
    /// One that is stored as unsupported may only have failed to read once, for example during a
    /// NAS stall. Temporary failures look the same as damaged files, so each scheduled rescan
    /// tries all of them once more. Files of other types aren't read. One whose ending counts
    /// as a photo only since a newer version is found here too.
    public func readsMedia(isScheduled: Bool) -> Bool {
        !isUnchanged || isScheduled && known?.kind == .unsupported
    }

    /// Whether a check reads the fingerprint.
    /// - Parameters:
    ///   - isHashing: Whether it reads more than those that can't wait. Opening a folder doesn't.
    ///   - twinIDsToRead: The present items that it reads once although nothing seems to have changed.
    ///   - hasFailed: Whether that was tried with this file before, in vain.
    public func fingerprintRead(isHashing: Bool, twinIDsToRead: Set<Int64>, hasFailed: Bool) -> FingerprintRead {
        if needsFingerprint { return hasFailed ? .no : .required }
        guard isHashing else { return .no }
        if isUnchanged, let known, twinIDsToRead.contains(known.id) { return .ifLimitAllows }
        // Those that didn't change are read afterwards, labeled ones first
        // (`CatalogIndexer.fingerprintWhatIsLeft`), so that they don't hold up the check. But if the time of a
        // labeled one is a little different, its item takes that over with the fingerprint. Without this,
        // it would have to be read once more after that.
        let isUrgent = !isUnchanged || known.map { $0.isAnnotated && $0.modifiedAt != file.modifiedAt } ?? false
        let lacksFingerprint = !isKnownFile || known?.contentFingerprint == nil
        return isUrgent && lacksFingerprint && !hasFailed ? .ifLimitAllows : .no
    }

    // MARK: - What comes of it

    /// The present item if nothing seemed to have changed, but `reading` shows another photo in its
    /// place. The item for that one needs the details too, which weren't read.
    public func itemReplacedUnnoticed(by reading: FileReading) -> MediaItem? {
        guard isUnchanged, reading.media == nil, let known,
              KnownFile(known).isOtherPhoto(than: reading.fingerprint) else {
            return nil
        }
        return known
    }

    /// The ID of the present item if a check that was to read it again as a twin is done with that: it
    /// has read the fingerprint, or another file is there, which is read because it is new.
    public func doneTwinID(readsFingerprint: Bool) -> Int64? {
        present.flatMap { readsFingerprint || !file.isFile(of: $0) ? $0.id : nil }
    }

    /// Whose file it is, and what is saved. Nil if the fingerprint would have to decide that, but
    /// couldn't be read: the file is left out then, and the next check tries again.
    public func outcome(of reading: FileReading) -> Outcome? {
        let fingerprint = reading.fingerprint
        guard fingerprint != nil || !isInDoubt else {
            return nil
        }
        let owner = fingerprint == nil ? known : Self.owner(of: file, fingerprint: fingerprint, among: sameName)
        let isUpdated = !isUnchanged || reading.isMediaRead
            || owner?.isListed(as: file.path, otherName: file.otherName) != true
        // Reading a twin or a photo in doubt often only confirms what is known.
        let hasNewDetails = fingerprint != nil
            && (owner?.contentFingerprint != fingerprint || owner?.modifiedAt != file.modifiedAt)
        return Outcome(
            owner: owner,
            displaced: present.flatMap { $0.isAnnotated && $0.id != owner?.id ? $0 : nil },
            isReplacement: present.map { $0.id != owner?.id || !file.isFile(of: $0) } ?? false,
            isNewFile: owner.map(file.isFile) != true,
            isUpdated: isUpdated,
            isSaved: isUpdated || hasNewDetails
        )
    }

    /// A labeled item takes over a changed file only if `fingerprint` says that it is the same photo.
    private static func owner(
        of file: ListedFile, fingerprint: ContentFingerprint?, among sameName: [MediaItem]
    ) -> MediaItem? {
        let owner = KnownFile.owner(
            ofFileWithSize: file.fileSize, modifiedAt: file.modifiedAt, fingerprint: fingerprint,
            among: sameName.map { KnownFile($0) }
        )
        return owner.flatMap { owner in sameName.first { $0.id == owner.itemID } }
    }
}
