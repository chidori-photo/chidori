import Testing
@testable import ChidoriDomain

@Test func photoExtensionsMatchCaseInsensitively() {
    let extensions = ["jpg", "jpeg", "jpe", "jfif", "png", "gif", "webp", "psd", "heic", "heif"]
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
    for name in ["raw.CR2", "scan.tiff", "bitmap.bmp", "notes.txt", "README", "archive.jpg.part", "trailing."] {
        #expect(EntryClassifier.mediaKind(forFileName: name) == .unsupported)
    }
    #expect(EntryClassifier.mediaKind(forFileName: ".hidden.jpg") == .photo)
}

@Test func junkNamesAreRecognizedCaseInsensitively() {
    for name in [".DS_Store", ".ds_store", "._IMG_0001.JPG", "._", "@eaDir", "@EADIR", "#recycle", "#RECYCLE", "Thumbs.db", "thumbs.DB", "lost+found", "LOST+FOUND"] {
        #expect(EntryClassifier.isJunk(name: name))
    }
    for name in [".DS_Store2", "photo.jpg", "._not-a-prefix-but-actually-it-is", "my._file", "folder", "Thumbs.dbx", "lost+found-ish"] {
        let expected = name.hasPrefix("._")
        #expect(EntryClassifier.isJunk(name: name) == expected)
    }
    #expect(!EntryClassifier.isJunk(name: ".hidden.jpg"))
}
