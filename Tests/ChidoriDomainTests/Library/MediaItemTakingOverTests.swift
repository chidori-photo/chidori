// Covers features/labeling/labels-and-moves.feature.
import Testing
@testable import ChidoriDomain

private func fingerprint(_ digit: Character?) throws -> ContentFingerprint? {
    guard let digit else { return nil }
    return try ContentFingerprint(fileSize: 200, sha256: String(repeating: digit, count: 64))
}

/// A labeled photo that is missing from its old place.
private func missingItem(
    label: Label? = nil, hasKeywords: Bool = false, fingerprintDigit: Character? = "b"
) throws -> MediaItem {
    try MediaItem(
        id: 1, volumeID: 2, folderID: 3, kind: .photo, path: RelativePath("Library/Old/a.jpg"),
        metadata: .photo(PhotoMetadata(width: 10, height: 20)), fileSize: 200, modifiedAt: 1_000,
        dateAdded: 5_000, contentFingerprint: try fingerprint(fingerprintDigit), isMissing: true, isProvisional: true,
        colorLabel: label, hasKeywords: hasKeywords)
}

/// The new item in the place that the photo moved to. Everything about it is different.
private func newItem(
    label: Label? = nil, hasKeywords: Bool = false, fingerprintDigit: Character? = "b"
) throws -> MediaItem {
    try MediaItem(
        id: 11, volumeID: 12, folderID: 13, kind: .video, path: RelativePath("Library/New/b.mov"),
        metadata: .video(VideoMetadata(width: 30, height: 40)), fileSize: 200, modifiedAt: 2_000,
        dateAdded: 6_000,
        contentFingerprint: try fingerprint(fingerprintDigit),
        isProvisional: true, colorLabel: label, hasKeywords: hasKeywords, otherName: "B.mov")
}

@Test func aMovedPhotoKeepsItsIdentityAndTakesOverPlaceAndFile() throws {
    let new = try newItem()
    #expect(try missingItem(label: .red, hasKeywords: true).takingOver(new) == MediaItem(
        id: 1, volumeID: 2, folderID: 13, kind: .video, path: new.path,
        metadata: new.metadata, fileSize: 200, modifiedAt: 2_000,
        dateAdded: 5_000, contentFingerprint: new.contentFingerprint, isMissing: false, isProvisional: false,
        colorLabel: .red, hasKeywords: true, otherName: "B.mov"))
}

@Test(arguments: [
    (nil, nil, nil), (.red, nil, .red), (nil, .blue, .blue), (.red, .red, .red),
] as [(Label?, Label?, Label?)])
func aMovedPhotoHasTheLabelOfEither(missing: Label?, new: Label?, expected: Label?) throws {
    let moved = try #require(try missingItem(label: missing).takingOver(newItem(label: new)))
    #expect(moved.colorLabel == expected)
}

@Test func twoDifferentLabelsAreNeverMerged() throws {
    #expect(try missingItem(label: .red).takingOver(newItem(label: .blue)) == nil)
    #expect(try missingItem(label: .red, hasKeywords: true).takingOver(newItem(label: .blue, hasKeywords: true)) == nil)
}

@Test(arguments: [false, true], [false, true])
func aMovedPhotoHasKeywordsIfEitherHas(missing: Bool, new: Bool) throws {
    let moved = try #require(try missingItem(hasKeywords: missing).takingOver(newItem(hasKeywords: new)))
    #expect(moved.hasKeywords == (missing || new))
}

@Test func takingOverRefusesWhenTheMissingItemIsNotMissing() throws {
    let present = try newItem()
    #expect(try present.takingOver(present) == nil)
}

@Test func takingOverRefusesWhenTheNewItemIsMissing() throws {
    #expect(try missingItem().takingOver(try missingItem()) == nil)
}

@Test func takingOverRefusesWhenFingerprintsDiffer() throws {
    #expect(try missingItem().takingOver(try newItem(fingerprintDigit: "c")) == nil)
}

@Test func takingOverRefusesWhenThereIsNoFingerprint() throws {
    #expect(try missingItem(fingerprintDigit: nil).takingOver(try newItem(fingerprintDigit: nil)) == nil)
    #expect(try missingItem(fingerprintDigit: nil).takingOver(try newItem()) == nil)
    #expect(try missingItem().takingOver(try newItem(fingerprintDigit: nil)) == nil)
}

@Test func annotationsAreReplacedByThoseOfTheOtherItem() throws {
    let item = try missingItem(label: .red, hasKeywords: true)
    let plain = try missingItem()
    #expect(item.withAnnotations(of: nil) == plain)
    #expect(try item.withAnnotations(of: newItem()) == plain)
    #expect(try missingItem().withAnnotations(of: newItem(label: .blue, hasKeywords: true))
        == missingItem(label: .blue, hasKeywords: true))
}
