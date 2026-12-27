/// Pure filename rules for indexing: junk filtering and media kind classification.
///
/// Extension matching is case-insensitive and locale-independent through
/// `CanonicalText.folded`, matching decision 0001. Classification only chooses
/// the kind; a file whose content cannot be decoded still becomes an
/// unsupported item rather than disappearing.
public enum EntryClassifier {
    /// OS/NAS junk names are never indexed as files or walked as folders.
    /// Those that start with a dot are already covered by the hidden-name rule.
    private static let junkNames: Set<String> = [
        "@eadir", "#recycle", "thumbs.db", "lost+found",
    ]

    /// An ending that is added here also makes photos of the files that are in the catalog as
    /// unsupported: the next check for changes reads them (`CatalogIndexer.rescanFolder`).
    private static let photoExtensions: Set<String> = [
        "jpg", "jpeg", "jpe", "jfif", "png", "gif", "webp", "psd", "heic", "heif", "tif", "tiff",
    ]

    private static let videoExtensions: Set<String> = [
        "mkv", "mp4", "m4v", "mov", "webm",
    ]

    /// True when a file or folder must never be indexed: its name is hidden,
    /// which means it starts with a dot (`.dtrash`, `.DS_Store`, `._photo.jpg`),
    /// or it is known system metadata.
    public static func isJunk(name: String) -> Bool {
        // Look at the first Unicode scalar, not the first `Character`: Swift
        // joins a dot and a following accent into one character, which isn't
        // equal to ".".
        name.unicodeScalars.first == "." || junkNames.contains(CanonicalText.folded(name))
    }

    /// Classifies a regular file by its extension: photo, video or unsupported.
    public static func mediaKind(forFileName name: String) -> MediaKind {
        let ext = extensionName(of: name)
        if photoExtensions.contains(ext) {
            return .photo
        }
        if videoExtensions.contains(ext) {
            return .video
        }
        return .unsupported
    }

    /// Returns the folded extension after the last dot, or an empty string.
    private static func extensionName(of name: String) -> String {
        let scalars = Array(name.unicodeScalars)
        guard let dotIndex = scalars.lastIndex(of: "."),
              dotIndex < scalars.count - 1 else {
            return ""
        }
        var ext = ""
        for scalar in scalars[(dotIndex + 1)...] {
            ext.unicodeScalars.append(scalar)
        }
        return CanonicalText.folded(ext)
    }
}
