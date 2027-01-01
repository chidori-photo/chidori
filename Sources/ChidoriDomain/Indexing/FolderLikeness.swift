/// Whether a folder that is gone is one that appeared next to it, so that it only has another name (#643).
/// Names, sizes and times have to say so for everything in it. This compares one folder in it at a time with
/// the one in the same place of the new folder, because each has to be listed on the NAS first.
///
/// It says nothing about the content of the photos. Whoever gives the folder its new name reads the annotated
/// ones first.
public enum FolderLikeness: Equatable, Sendable {
    /// What a listing of a folder shows, without junk and hidden files. Each name is there once, apart from
    /// case and Unicode form.
    public struct Listing: Sendable {
        public struct Subfolder: Sendable {
            let path: RelativePath
            let otherName: String?

            /// - Parameter otherName: The second of two names that differ only by case or Unicode form.
            public init(path: RelativePath, otherName: String? = nil) {
                self.path = path
                self.otherName = otherName
            }
        }

        public struct File: Sendable {
            let path: RelativePath
            let otherName: String?
            let fileSize: Int64?
            let modifiedAt: Int64?

            /// - Parameter modifiedAt: In milliseconds since the Unix epoch. Nil if the NAS didn't say it, as
            ///   for the size.
            public init(path: RelativePath, otherName: String? = nil, fileSize: Int64?, modifiedAt: Int64?) {
                self.path = path
                self.otherName = otherName
                self.fileSize = fileSize
                self.modifiedAt = modifiedAt
            }
        }

        let subfolders: [Subfolder]
        let files: [File]

        public init(subfolders: [Subfolder], files: [File]) {
            self.subfolders = subfolders
            self.files = files
        }
    }

    /// One folder that fits. The whole folder does once all those in it do.
    public struct Fit: Equatable, Sendable {
        /// How many of its files aren't empty. Empty ones are all alike, so they show nothing.
        public let filesWithContent: Int
        /// The known folders in it that have to fit too. Missing ones whose folder is there are among them,
        /// because the next check would bring back what is in them.
        public let subfolders: [Folder]
        /// The missing folders in it that aren't there, so nothing in them is there either.
        public let absentSubfolders: [Folder]
        /// The missing items directly in it whose files aren't there. All others that are annotated have to be
        /// read before the folder gets its new name, because the next check could bring them back.
        public let absentItemIDs: Set<Int64>
    }

    /// What is clear about a folder before the one in the new place is listed.
    public enum BeforeListing: Equatable, Sendable {
        case hasToBeListed
        /// Nothing is known to be in it, so nothing could differ.
        case fitsUnlisted
        /// As `FolderLikeness.unknown`.
        case unknown
    }

    /// Nobody knows what should be in the folder: indexing stopped in the middle of it. It could be the right
    /// one, so no other one may count as that either.
    case unknown
    case different
    case fits(Fit)

    /// Whether a folder has to be listed to compare it.
    ///
    /// - Parameters:
    ///   - hasItems: Whether any item is directly in it, also a missing or unsupported one.
    ///   - knowsSubfolders: Whether any folder is known directly in it, also a missing one.
    public static func beforeListing(_ folder: Folder, hasItems: Bool, knowsSubfolders: Bool) -> BeforeListing {
        guard folder.wasNeverFinished else { return .hasToBeListed }
        if hasItems { return .unknown }
        return knowsSubfolders ? .hasToBeListed : .fitsUnlisted
    }

    /// Compares a folder as the catalog has it with a listing of the one in the new place.
    ///
    /// If it was completely indexed once, both have to have the same files and folders. What is missing may be
    /// there or not, but nothing else may be. If it never was, only the folders that it is known to have must
    /// be there.
    ///
    /// Names have to be spelled the same. Where a name is there in two spellings, nothing fits.
    ///
    /// - Parameters:
    ///   - items: Everything directly in the folder, also missing and unsupported files.
    ///   - subfolders: All known folders directly in it, also missing ones.
    public static func compare(
        _ folder: Folder, items: [MediaItem], subfolders: [Folder], with listing: Listing
    ) -> FolderLikeness {
        guard beforeListing(folder, hasItems: !items.isEmpty, knowsSubfolders: !subfolders.isEmpty) != .unknown else {
            return .unknown
        }
        // `uniquingKeysWith` says which one to keep of two with one name. There is only one.
        let listedFolders = Dictionary(
            listing.subfolders.map { ($0.path.canonicalName, $0) }, uniquingKeysWith: { first, _ in first })
        var found: [Folder] = []
        var absent: [Folder] = []
        for subfolder in subfolders {
            guard let listed = listedFolders[subfolder.path.canonicalName] else {
                guard subfolder.isMissing else { return .different }
                absent.append(subfolder)
                continue
            }
            guard subfolder.otherName == nil, listed.otherName == nil,
                  isSameName(subfolder.path, listed.path) else { return .different }
            found.append(subfolder)
        }
        guard !folder.wasNeverFinished else {
            return .fits(Fit(filesWithContent: 0, subfolders: found, absentSubfolders: absent, absentItemIDs: []))
        }
        // Each one found is another one of the listing, so this leaves no unknown one.
        guard found.count == listing.subfolders.count else { return .different }

        // Several missing items can share a name with each other and with a present one.
        let itemsByName = Dictionary(grouping: items, by: \.path.canonicalName)
        var filesWithContent = 0
        var presentCount = 0
        var absentItemIDs = Set(items.lazy.filter(\.isMissing).map(\.id))
        for file in listing.files {
            guard let size = file.fileSize, let time = file.modifiedAt, file.otherName == nil else {
                return .different
            }
            let owners = itemsByName[file.path.canonicalName, default: []].filter {
                $0.otherName == nil && isSameName($0.path, file.path)
                    && KnownFile($0).isSameFile(size: size, modifiedAt: time)
            }
            guard !owners.isEmpty else { return .different }
            for owner in owners {
                if owner.isMissing { absentItemIDs.remove(owner.id) } else { presentCount += 1 }
            }
            if size > 0 { filesWithContent += 1 }
        }
        guard presentCount == items.count(where: { !$0.isMissing }) else { return .different }
        return .fits(Fit(
            filesWithContent: filesWithContent, subfolders: found, absentSubfolders: absent,
            absentItemIDs: absentItemIDs))
    }

    private static func isSameName(_ path: RelativePath, _ other: RelativePath) -> Bool {
        RelativePath.isSameSpelling(path.lastComponent, other.lastComponent)
    }
}

/// How comparing a folder that is gone with one that appeared ended, with everything in both.
public enum FolderPairOutcome: Equatable, Sendable {
    case fits(LikeFolders)
    case different
    /// `FolderLikeness.unknown`, for any folder in it.
    case unknown
    /// A folder in it couldn't be read, not even when it was tried again.
    case unreadable
}

/// A folder that is gone, and one that appeared next to it and fits with everything in it.
public struct LikeFolders: Hashable, Sendable {
    public let goneID: Int64
    public let newPath: RelativePath
    /// In all folders together (`FolderLikeness.Fit.filesWithContent`).
    public let filesWithContent: Int

    public init(goneID: Int64, newPath: RelativePath, filesWithContent: Int) {
        self.goneID = goneID
        self.newPath = newPath
        self.filesWithContent = filesWithContent
    }

    /// The pairs of which nobody can doubt that they are the same folder: neither of the two fits any other
    /// one, and at least one file shows it. None, if any pair couldn't be compared, because that one could be
    /// the right one.
    ///
    /// - Parameter all: One outcome for each folder that is gone with each new one in the same listing.
    public static func certain(among all: [FolderPairOutcome]) -> [LikeFolders] {
        var fitting: [LikeFolders] = []
        for outcome in all {
            switch outcome {
            case .fits(let pair): fitting.append(pair)
            case .different: continue
            case .unknown, .unreadable: return []
            }
        }
        let byGone = Dictionary(grouping: fitting, by: \.goneID)
        let byNew = Dictionary(grouping: fitting, by: \.newPath.canonicalKey)
        // A pair without such a file still makes others doubtful.
        return fitting.filter {
            $0.filesWithContent > 0 && byGone[$0.goneID]?.count == 1 && byNew[$0.newPath.canonicalKey]?.count == 1
        }
    }
}
