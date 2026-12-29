/// A file in a folder's listing whose size and modification time are known.
public struct ListedFile: Sendable {
    public let path: RelativePath
    /// The second of two names that differ only by case or Unicode form.
    public let otherName: String?
    public let fileSize: Int64
    public let modifiedAt: Int64

    public init(path: RelativePath, otherName: String?, fileSize: Int64, modifiedAt: Int64) {
        self.path = path
        self.otherName = otherName
        self.fileSize = fileSize
        self.modifiedAt = modifiedAt
    }

    /// The file that `item` was last seen with.
    public init(of item: MediaItem) {
        self.init(path: item.path, otherName: item.otherName, fileSize: item.fileSize, modifiedAt: item.modifiedAt)
    }

    /// Whether this is the file that `item` was last seen with, as far as size and time
    /// tell. If its time differs by less than a second, the item keeps the one it has,
    /// unless it has a label or keywords (`KnownFile.needsProof`).
    public func isFile(of item: MediaItem) -> Bool {
        KnownFile(item).isSameFile(size: fileSize, modifiedAt: modifiedAt)
    }
}

/// What was read from a file, of what the caller asked for.
public struct FileReading: Sendable {
    /// Nil if it wasn't read. An unknown format or a file that can't be decoded is
    /// `.unsupported`, and stays visible in the catalog instead of disappearing.
    public var media: TechnicalMetadata?
    /// Nil if it wasn't read, or if that failed.
    public var fingerprint: ContentFingerprint?
    /// Why the fingerprint couldn't be read. Nil also if the file changed or was gone.
    public var fingerprintFailure: PhotoReadFailure?
    /// Whether something failed that also fails when the NAS is gone.
    public var needsConnectionCheck = false
    /// Whether `media` is only `.unsupported` because ffprobe is missing.
    public var lacksFFprobe = false

    public init() {}

    /// Whether something was read that only a photo or video has.
    var isMediaRead: Bool { media.map { $0.kind != .unsupported } ?? false }

    /// Whether the details of a photo or video were tried to read in vain.
    public func failedToReadMedia(of file: ListedFile) -> Bool {
        media?.kind == .unsupported && EntryClassifier.mediaKind(forFileName: file.path.lastComponent) != .unsupported
    }

    /// Whether the file isn't the listed one anymore, if its fingerprint was to be read.
    public var showsOtherFile: Bool { fingerprint == nil && !needsConnectionCheck }

    /// Whether a later connection check can use the file: only one that could be read
    /// and isn't empty shows whether the NAS still answers.
    public func showsThatNASAnswers(_ file: ListedFile) -> Bool {
        file.fileSize > 0 && (isMediaRead || fingerprint != nil)
    }
}
