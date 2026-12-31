// Covers features/indexing/media-model.feature, and thumbnails of renamed files
// in features/indexing/name-conflicts.feature.
import Testing
@testable import ChidoriDomain

private let hash64 = String(repeating: "b", count: 64)

private func validPhotoItem(
    id: Int64 = 1,
    volumeID: Int64 = 2,
    folderID: Int64 = 3,
    kind: MediaKind = .photo,
    path: String = "Library/2024/IMG_0001.JPG",
    metadata: TechnicalMetadata? = nil,
    fileSize: Int64 = 1234,
    modifiedAt: Int64 = 1_700_000_000_000,
    fingerprint: ContentFingerprint? = nil,
    isMissing: Bool = false,
    isProvisional: Bool = false,
    colorLabel: Label? = nil,
    rating: Rating = .unrated,
    hasKeywords: Bool = false,
    otherName: String? = nil
) throws -> MediaItem {
    let resolvedMetadata = try metadata ?? .photo(PhotoMetadata(width: 100, height: 50))
    return try MediaItem(
        id: id,
        volumeID: volumeID,
        folderID: folderID,
        kind: kind,
        path: try RelativePath(path),
        metadata: resolvedMetadata,
        fileSize: fileSize,
        modifiedAt: modifiedAt,
        dateAdded: 1_700_000_001_000,
        contentFingerprint: fingerprint,
        isMissing: isMissing,
        isProvisional: isProvisional,
        colorLabel: colorLabel,
        rating: rating,
        hasKeywords: hasKeywords,
        otherName: otherName
    )
}

@Test func mediaItemExposesDisplayNameAndMatchingFingerprint() throws {
    let fingerprint = try ContentFingerprint(fileSize: 1234, sha256: hash64)
    let item = try validPhotoItem(fingerprint: fingerprint)
    #expect(item.displayName == "IMG_0001.JPG")
    #expect(item.contentFingerprint == fingerprint)
}

@Test func mediaItemRejectsInvalidIdentitySizeKindOrMetadataPairing() {
    let photo = TechnicalMetadata.photo(try! PhotoMetadata(width: 100, height: 50))
    let video = TechnicalMetadata.video(try! VideoMetadata(width: 100, height: 50, durationMilliseconds: 10, codec: "h264"))

    #expect(throws: CatalogError.invalidMediaItem) {
        _ = try validPhotoItem(id: 0)
    }
    #expect(throws: CatalogError.invalidMediaItem) {
        _ = try validPhotoItem(volumeID: 0)
    }
    #expect(throws: CatalogError.invalidMediaItem) {
        _ = try validPhotoItem(folderID: 0)
    }
    #expect(throws: CatalogError.invalidMediaItem) {
        _ = try validPhotoItem(fileSize: -1)
    }
    #expect(throws: CatalogError.invalidMediaItem) {
        _ = try validPhotoItem(kind: .photo, metadata: video)
    }
    #expect(throws: CatalogError.invalidMediaItem) {
        _ = try validPhotoItem(kind: .video, metadata: photo)
    }
    #expect(throws: CatalogError.invalidMediaItem) {
        _ = try validPhotoItem(kind: .unsupported, metadata: photo)
    }
    #expect(throws: CatalogError.invalidMediaItem) {
        _ = try validPhotoItem(kind: .photo, metadata: .unsupported)
    }
    let mismatched = try? ContentFingerprint(fileSize: 9999, sha256: hash64)
    #expect(throws: CatalogError.invalidMediaItem) {
        _ = try validPhotoItem(fingerprint: mismatched)
    }
}

@Test func mediaItemAcceptsValidVideoAndUnsupportedKinds() throws {
    let videoMetadata = try VideoMetadata(
        width: 1920,
        height: 1080,
        durationMilliseconds: 1000,
        codec: "h264"
    )
    let video = try validPhotoItem(kind: .video, metadata: .video(videoMetadata))
    #expect(video.kind == .video)

    let unsupported = try validPhotoItem(kind: .unsupported, metadata: .unsupported)
    #expect(unsupported.kind == .unsupported)
}

@Test func fileInANewSpellingKeepsItsThumbnail() throws {
    let item = try validPhotoItem()
    #expect(try validPhotoItem(path: "Library/2024/img_0001.jpg").isSameFile(as: item))
    #expect(try !validPhotoItem(path: "Library/2024/IMG_0002.JPG").isSameFile(as: item))
}

/// An unsupported file can keep a rating or keywords from when it was a photo, but can't get a new one.
@Test func anUnsupportedItemRefusesANewRatingOrKeywordButCanLoseALegacyOne() throws {
    let plain = try validPhotoItem(kind: .unsupported, metadata: .unsupported)
    #expect(plain.rating == .unrated && !plain.hasKeywords)
    #expect(plain.withRating(.stars(.three)) == nil)
    #expect(plain.withRating(.rejected) == nil)
    #expect(plain.withKeywords(true) == nil)
    #expect(plain.withRating(.unrated)?.rating == .unrated)
    #expect(plain.withKeywords(false)?.hasKeywords == false)

    let legacy = try validPhotoItem(
        kind: .unsupported, metadata: .unsupported, rating: .stars(.two), hasKeywords: true
    )
    #expect(legacy.withRating(.stars(.three)) == nil)
    #expect(legacy.withRating(.rejected) == nil)
    #expect(legacy.withKeywords(true) == nil)
    #expect(legacy.withRating(.unrated)?.rating == .unrated)
    #expect(legacy.withKeywords(false)?.hasKeywords == false)
}

/// Undo and matching put back what the user gave it before.
@Test func anUnsupportedItemTakesWhatTheCatalogSaysItHas() throws {
    let plain = try validPhotoItem(kind: .unsupported, metadata: .unsupported)
    let photo = try validPhotoItem(rating: .stars(.two), hasKeywords: true)
    let both = try validPhotoItem(
        kind: .unsupported, metadata: .unsupported, rating: .stars(.two), hasKeywords: true
    )
    #expect(plain.withStoredRating(.stars(.two)).withStoredKeywords(true) == both)
    #expect(plain.withAnnotations(of: photo) == both)
}

@Test func emptyFileIsNeverProvisional() throws {
    #expect(try !validPhotoItem(fileSize: 0, isProvisional: true).isProvisional)
    #expect(try validPhotoItem(fileSize: 1, isProvisional: true).isProvisional)
}

@Test func missingItemHasNoSecondName() throws {
    let item = try validPhotoItem(isMissing: true, otherName: "img_0001.jpg")
    #expect(item.isMissing && item.otherName == nil)
}

@Test func mediaItemSecondNameIsAnotherSpellingOfTheSameName() throws {
    #expect(try validPhotoItem(otherName: "img_0001.jpg").otherName == "img_0001.jpg")
    #expect(try validPhotoItem(
        path: "Library/2024/Caf\u{00E9}.jpg", otherName: "Cafe\u{0301}.jpg"
    ).otherName == "Cafe\u{0301}.jpg")

    for otherName in ["", "other.jpg", "IMG_0001.JPG", "2024/IMG_0001.JPG"] {
        #expect(try validPhotoItem(otherName: otherName).otherName == nil)
    }
}

@Test func anItemCanBeMatchedOnlyWithAKnownFingerprintAndWhenItIsNotNewOrAnnotated() throws {
    let fingerprint = try ContentFingerprint(fileSize: 1234, sha256: hash64)
    #expect(try validPhotoItem(fingerprint: fingerprint).canBeMatched)
    #expect(try !validPhotoItem(fingerprint: nil).canBeMatched)
    #expect(try !validPhotoItem(fingerprint: fingerprint, isProvisional: true).canBeMatched)

    #expect(try validPhotoItem(fingerprint: fingerprint, isProvisional: true, colorLabel: .red).canBeMatched)
    #expect(try validPhotoItem(
        fingerprint: fingerprint, isProvisional: true, rating: .stars(.one)
    ).canBeMatched)
    #expect(try validPhotoItem(
        fingerprint: fingerprint, isProvisional: true, hasKeywords: true
    ).canBeMatched)
}

@Test func ratingsCountOnlyWhereTheFileCanHaveThemOrAlreadyHasOne() throws {
    #expect(try validPhotoItem().countsForRatings)
    #expect(try validPhotoItem(rating: .stars(.two)).countsForRatings)
    #expect(try validPhotoItem(kind: .unsupported, metadata: .unsupported).countsForRatings == false)
    #expect(try validPhotoItem(
        kind: .unsupported, metadata: .unsupported, rating: .stars(.two)
    ).countsForRatings)
    #expect(try validPhotoItem(
        kind: .unsupported, metadata: .unsupported, rating: .rejected
    ).countsForRatings)
}

@Test func aListingTellsDisplaySpellingsApartAndComparesTheSecondName() throws {
    let named = try validPhotoItem(
        path: "Library/2024/Caf\u{00E9}.jpg", otherName: "Cafe\u{0301}.jpg"
    )
    let samePath = try RelativePath("Library/2024/Caf\u{00E9}.jpg")
    let otherSpelling = try RelativePath("Library/2024/Cafe\u{0301}.jpg")
    #expect(try named.isListed(as: samePath, otherName: "Cafe\u{0301}.jpg"))
    #expect(try !named.isListed(as: samePath, otherName: nil))
    #expect(try !named.isListed(as: otherSpelling, otherName: "Cafe\u{0301}.jpg"))

    let plain = try validPhotoItem()
    let plainPath = try RelativePath("Library/2024/IMG_0001.JPG")
    #expect(try plain.isListed(as: plainPath, otherName: nil))
    #expect(try !plain.isListed(as: plainPath, otherName: "img_0001.jpg"))
    #expect(try !plain.isListed(as: RelativePath("Library/2024/img_0001.jpg"), otherName: nil))
}

@Test func aFileIsTheSameOnlyWithTheSamePlaceSizeTimeKindPresenceAndKnownFingerprint() throws {
    let (a, b) = (
        try ContentFingerprint(fileSize: 1234, sha256: String(repeating: "a", count: 64)),
        try ContentFingerprint(fileSize: 1234, sha256: String(repeating: "b", count: 64))
    )
    let base = try validPhotoItem(fingerprint: a)
    #expect(try base.isSameFile(as: validPhotoItem(path: "Library/2024/img_0001.jpg", fingerprint: a)))
    #expect(try !base.isSameFile(as: validPhotoItem(path: "Library/2024/IMG_0002.JPG", fingerprint: a)))
    #expect(try !base.isSameFile(as: validPhotoItem(fileSize: 1235)))
    #expect(try !base.isSameFile(as: validPhotoItem(modifiedAt: 1_700_000_000_001, fingerprint: a)))
    #expect(try !base.isSameFile(as: validPhotoItem(
        kind: .video,
        metadata: .video(try VideoMetadata(width: 100, height: 50, durationMilliseconds: 10, codec: "h264")),
        fingerprint: a
    )))
    #expect(try !base.isSameFile(as: validPhotoItem(fingerprint: a, isMissing: true)))

    let without = try validPhotoItem()
    #expect(try without.isSameFile(as: validPhotoItem()))
    #expect(try without.isSameFile(as: base))
    #expect(try base.isSameFile(as: without))
    #expect(try base.isSameFile(as: validPhotoItem(fingerprint: a)))
    #expect(try !base.isSameFile(as: validPhotoItem(fingerprint: b)))
}

@Test func anItemIsStillInPlaceOnlyInTheSameFolderWithTheSameNameAndFile() throws {
    let shown = try validPhotoItem()
    #expect(try shown.isStillInPlace(shown))
    #expect(try validPhotoItem(path: "Library/2024/img_0001.jpg").isStillInPlace(shown))
    #expect(try validPhotoItem(modifiedAt: 1_700_000_000_500).isStillInPlace(shown))

    #expect(try !validPhotoItem(folderID: 4).isStillInPlace(shown))
    #expect(try !validPhotoItem(path: "Library/2024/IMG_0002.JPG").isStillInPlace(shown))
    #expect(try !validPhotoItem(fileSize: 1235).isStillInPlace(shown))
    #expect(try !validPhotoItem(modifiedAt: 1_700_000_001_000).isStillInPlace(shown))
}

@Test func twoItemsAreInTheSamePlaceOnlyWithTheSameFolderAndCanonicalName() throws {
    let item = try validPhotoItem(folderID: 3, path: "Library/2024/IMG_0001.JPG")
    #expect(try item.isInSamePlace(as: validPhotoItem(folderID: 3, path: "Library/elsewhere/img_0001.jpg")))
    #expect(try !item.isInSamePlace(as: validPhotoItem(folderID: 4, path: "Library/2024/IMG_0001.JPG")))
    #expect(try !item.isInSamePlace(as: validPhotoItem(folderID: 3, path: "Library/2024/IMG_0002.JPG")))
}
