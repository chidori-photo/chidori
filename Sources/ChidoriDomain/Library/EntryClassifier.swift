/// Pure filename rules for indexing: junk filtering and media kind classification.
///
/// Extension matching is case-insensitive and locale-independent through
/// `CanonicalText.folded`, matching decision 0001. Classification only chooses
/// the kind; a file whose content cannot be decoded still becomes an
/// unsupported item rather than disappearing.
public enum EntryClassifier {
    /// OS/NAS junk names are never indexed as files or walked as folders.
    private static let junkNames: Set<String> = [
        ".ds_store", "@eadir", "#recycle", "thumbs.db", "lost+found",
    ]

    private static let photoExtensions: Set<String> = [
        "jpg", "jpeg", "jpe", "jfif", "png", "gif", "webp", "psd", "heic", "heif",
    ]

    private static let videoExtensions: Set<String> = [
        "mkv", "mp4", "m4v", "mov", "webm",
    ]

    /// True when an entry name is system metadata that must never be indexed.
    public static func isJunk(name: String) -> Bool {
        let folded = CanonicalText.folded(name)
        if junkNames.contains(folded) {
            return true
        }
        // AppleDouble resource-fork files start with "._". Compare scalars so a
        // combining mark after "_" cannot hide the prefix from grapheme matching.
        let scalars = Array(folded.unicodeScalars)
        return scalars.count >= 2 && scalars[0].value == 46 && scalars[1].value == 95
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
