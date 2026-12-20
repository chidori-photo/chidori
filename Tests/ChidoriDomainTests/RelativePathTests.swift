import Testing
@testable import ChidoriDomain

private func pathError(_ raw: String) -> PathError? {
    do {
        _ = try RelativePath(raw)
        return nil
    } catch let error as PathError {
        return error
    } catch {
        return nil
    }
}

@Test func displaySpellingIsPreservedAndCanonicalKeyIsNormalized() throws {
    let path = try RelativePath("Café/Photo.JPG")
    #expect(path.displayPath == "Café/Photo.JPG")
    #expect(path.canonicalKey == "café/photo.jpg")
}

@Test func canonicalKeyMatchesNFDAndCaseVariants() throws {
    let nfc = try RelativePath("Café/Photo.JPG")
    let nfd = try RelativePath("Cafe\u{0301}/photo.jpg")
    let upper = try RelativePath("CAFÉ/PHOTO.JPG")
    #expect(nfc.canonicalKey == nfd.canonicalKey)
    #expect(nfc.canonicalKey == upper.canonicalKey)
    #expect(nfd.displayPath == "Cafe\u{0301}/photo.jpg")
}

@Test func canonicalKeyHandlesCJKEmojiAndIsIdempotent() throws {
    let path = try RelativePath("旅行/😀/Straße.JPG")
    #expect(path.canonicalKey == "旅行/😀/strasse.jpg")
    let reparsed = try RelativePath(path.canonicalKey)
    #expect(reparsed.canonicalKey == path.canonicalKey)
}

@Test func separatorsAreNormalized() throws {
    let path = try RelativePath("a//b/")
    #expect(path.displayPath == "a/b")
    #expect(path.canonicalKey == "a/b")
}

@Test func invalidPathsAreRejected() {
    #expect(pathError("") == .empty)
    #expect(pathError("///") == .empty)
    #expect(pathError("/absolute/path") == .absolute)
    #expect(pathError("a/./b") == .currentOrParentComponent("."))
    #expect(pathError("a/../b") == .currentOrParentComponent(".."))
    #expect(pathError("a\u{0}b") == .containsNUL)
}

@Test func backslashRemainsPartOfAName() throws {
    let path = try RelativePath("a\\b")
    #expect(path.displayPath == "a\\b")
    #expect(path.canonicalKey == "a\\b")
}
