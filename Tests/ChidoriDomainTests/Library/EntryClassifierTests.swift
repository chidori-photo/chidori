// Covers features/indexing/entry-classification.feature.
import Testing
@testable import ChidoriDomain

@Test func photoExtensionsMatchCaseInsensitively() {
    let extensions = ["jpg", "jpeg", "jpe", "jfif", "png", "gif", "webp", "psd", "heic", "heif", "tif", "tiff"]
    for ext in extensions {
        #expect(EntryClassifier.mediaKind(forFileName: "photo.\(ext)") == .photo)
        #expect(EntryClassifier.mediaKind(forFileName: "photo.\(ext.uppercased())") == .photo)
        #expect(EntryClassifier.mediaKind(forFileName: "PHOTO.\(ext.capitalized)") == .photo)
    }
}

@Test func videoExtensionsMatchCaseInsensitively() {
    let extensions = ["mkv", "mp4", "m4v", "mov", "webm"]
    for ext in extensions {
        #expect(EntryClassifier.mediaKind(forFileName: "clip.\(ext)") == .video)
        #expect(EntryClassifier.mediaKind(forFileName: "clip.\(ext.uppercased())") == .video)
        #expect(EntryClassifier.mediaKind(forFileName: "CLIP.\(ext.capitalized)") == .video)
    }
}

@Test func unsupportedExtensionsAndNamesAreUnsupportedKind() {
    // The first three are built like a TIFF, but the ending decides.
    for name in ["raw.CR2", "raw.dng", "raw.NEF", "scan.tiff.part", "bitmap.bmp", "notes.txt", "README", "archive.jpg.part", "trailing."] {
        #expect(EntryClassifier.mediaKind(forFileName: name) == .unsupported)
    }
}

@Test func junkNamesAreRecognizedCaseInsensitively() {
    for name in [".DS_Store", ".ds_store", "._IMG_0001.JPG", "._", "@eaDir", "@EADIR", "#recycle", "#RECYCLE", "Thumbs.db", "thumbs.DB", "lost+found", "LOST+FOUND"] {
        #expect(EntryClassifier.isJunk(name: name))
    }
    for name in ["photo.jpg", "my._file", "folder", "Thumbs.dbx", "lost+found-ish"] {
        #expect(!EntryClassifier.isJunk(name: name))
    }
}

@Test func namesStartingWithADotAreHidden() {
    // In the last name, Swift sees the dot and the accent as one character.
    for name in [".dtrash", ".hidden.jpg", ".Trashes", ".", ".\u{0301}photo.jpg"] {
        #expect(EntryClassifier.isJunk(name: name), "\(name)")
    }
    for name in ["Trip.2024", "a.dtrash", " .jpg", "…photo.jpg", ""] {
        #expect(!EntryClassifier.isJunk(name: name), "\(name)")
    }
}
