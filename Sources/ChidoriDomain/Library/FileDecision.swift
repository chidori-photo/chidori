/// What happens to one file in a folder's listing (domain invariant D5, decision 0017).
///
/// Index jobs and checks for changes list, read and save. This value only decides, from what they
/// found. So every case can be tested without a catalog or a NAS.
public struct FileDecision: Sendable {
    /// Whether a check reads the fingerprint.
    public enum FingerprintRead: Sendable {
        case no
        /// It can wait for another check, so it counts towards the limit of this one.
        case ifLimitAllows
        /// The labeled photo may not be the one in this place anymore. That can't wait, and it is rare.
        case required
    }

    private let file: ListedFile
    /// The items with the file's name. At most one of them is present.
    private let sameName: [MediaItem]
    /// The item that the file seems to belong to as long as nothing was read, or nil if it looks new.
    public let known: MediaItem?
    /// Whether the file may be another photo than that of `known`, although its size and time fit. If
    /// its fingerprint can't be read, nothing is decided: the file is left out, and the
    /// next check tries again.
    ///
    /// Whether a present item has a twin is up to scheduled rescans, because they would
    /// read all of these again each time (`CatalogIndexer.findTwins`).
    public let isInDoubt: Bool

    /// - Parameter missingIDsWithTwins: Those missing items with a label or keywords that share their
    ///   size and time with another photo in the catalog.
    public init(about file: ListedFile, among sameName: [MediaItem], missingIDsWithTwins: Set<Int64>) {
        self.file = file
        self.sameName = sameName
        known = Self.owner(of: file, fingerprint: nil, among: sameName)
        isInDoubt = known.map {
            file.isFile(of: $0) && KnownFile($0).needsProof(
                ofFileModifiedAt: file.modifiedAt, hasTwin: missingIDsWithTwins.contains($0.id)
            )
        } ?? false
    }

    /// The present item with the file's name, whether or not the file is its.
    public var present: MediaItem? { sameName.first { !$0.isMissing } }

    /// Whether the present item still has its file, as far as size and time tell.
    public var isUnchanged: Bool { known.map { !$0.isMissing && file.isFile(of: $0) } ?? false }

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
        // Of the files that didn't change, only labeled photos. The others are read afterwards
        // (`CatalogIndexer.fingerprintWhatIsLeft`), so that they don't hold up the check.
        let isUrgent = !isUnchanged || known?.isAnnotated == true
        let lacksFingerprint = known?.contentFingerprint == nil || known.map(file.isFile) == false
        return isUrgent && lacksFingerprint && !hasFailed ? .ifLimitAllows : .no
    }

    /// The item that the file belongs to, or nil if it needs a new one. A labeled item takes over a
    /// changed file only if `fingerprint` says that it is the same photo.
    public func owner(fingerprint: ContentFingerprint?) -> MediaItem? {
        fingerprint == nil ? known : Self.owner(of: file, fingerprint: fingerprint, among: sameName)
    }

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
