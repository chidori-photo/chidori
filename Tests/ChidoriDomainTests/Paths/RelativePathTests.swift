// Covers features/paths/canonical-paths.feature.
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
    #expect(pathError("///") == .absolute)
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

@Test func lastComponentPreservesDisplaySpelling() throws {
    let path = try RelativePath("Photos/2024/Trip.JPG")
    #expect(path.lastComponent == "Trip.JPG")
    let single = try RelativePath("Library")
    #expect(single.lastComponent == "Library")
}

@Test func lastComponentHandlesSlashFollowedByCombiningMark() throws {
    let path = try RelativePath("Photos/\u{0301}album")
    #expect(path.lastComponent == "\u{0301}album")
}

@Test func slashFollowedByACombiningMarkIsStillASeparator() throws {
    #expect(pathError("/\u{0301}etc/passwd") == .absolute)
    let path = try RelativePath("a//\u{0301}/b")
    #expect(path.displayPath == "a/\u{0301}/b")
    #expect(path.canonicalKey == "a/\u{0301}/b")
}

@Test func directChildRequiresExactParentSpellingAndSingleComponent() throws {
    let parent = try RelativePath("Library")
    #expect(try RelativePath("Library/2024").isDirectChild(of: parent))
    #expect(try !RelativePath("library/2024").isDirectChild(of: parent))
    #expect(try !RelativePath("Library/2024/deep").isDirectChild(of: parent))
    #expect(try !RelativePath("Elsewhere/2024").isDirectChild(of: parent))
    #expect(try !parent.isDirectChild(of: parent))

    let combiningChild = try RelativePath("Library/\u{0301}album")
    #expect(combiningChild.isDirectChild(of: parent))
    let nestedParent = try RelativePath("Library/Caf\u{00E9}")
    #expect(try RelativePath("Library/Caf\u{00E9}/Photo.JPG").isDirectChild(of: nestedParent))
    #expect(try !RelativePath("Library/Cafe\u{0301}/Photo.JPG").isDirectChild(of: nestedParent))
}

@Test func caseFoldingIsLocaleIndependent() throws {
    let dotted = try RelativePath("İstanbul/I")
    let expected = try RelativePath("i\u{0307}stanbul/i")
    #expect(dotted.canonicalKey == expected.canonicalKey)
    #expect(dotted.canonicalKey == "i\u{0307}stanbul/i")
}

@Test func foldersComeBeforeEverythingInsideThemInTheTree() throws {
    let before = [
        ("A", "B"), ("A", "A/c"), ("A", "A b"), ("A/c", "A b"), ("A/B", "A/B/c"),
        ("a", "B"), ("A/c", "B"),
    ]
    for (first, second) in before {
        #expect(try RelativePath(first).isBeforeInTree(try RelativePath(second)), "\(first) before \(second)")
        #expect(try !RelativePath(second).isBeforeInTree(try RelativePath(first)), "\(second) after \(first)")
    }
    #expect(try !RelativePath("A/B").isBeforeInTree(try RelativePath("A/B")))
    #expect(try !RelativePath("a/b").isBeforeInTree(try RelativePath("A/B")))
    #expect(try !RelativePath("A/B").isBeforeInTree(try RelativePath("a/b")))
}

@Test func optionalNamesMatchOnlyByTheirExactScalars() {
    #expect(RelativePath.isSameSpelling(nil, nil))
    #expect(!RelativePath.isSameSpelling(nil, "a"))
    #expect(!RelativePath.isSameSpelling("a", nil))
    #expect(RelativePath.isSameSpelling("Cafe\u{0301}", "Cafe\u{0301}"))
    #expect(!RelativePath.isSameSpelling("Café", "Cafe\u{0301}"))
    #expect(!RelativePath.isSameSpelling("a", "A"))
}
