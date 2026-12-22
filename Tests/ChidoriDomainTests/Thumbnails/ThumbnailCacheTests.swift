// Covers features/thumbnails/thumbnail-cache-key.feature.
import Testing
@testable import ChidoriDomain

private let validHexA = String(repeating: "a", count: 64)
private let validHexB = String(repeating: "b", count: 64)

private func makeKey(
    spec: ThumbnailSpec = .current,
    volumeID: Int64 = 1,
    path: String = "Library/Photos/IMG_0001.JPG",
    fileSize: Int64 = 1_234,
    modifiedAt: Int64 = 1_700_000_000_000,
    editVersion: Int64 = 0
) throws -> ThumbnailKey {
    try ThumbnailKey.make(
        spec: spec,
        volumeID: volumeID,
        path: RelativePath(path),
        fileSize: fileSize,
        modifiedAt: modifiedAt,
        editVersion: editVersion
    )
}

private func entry(
    key: ThumbnailKey,
    itemID: Int64,
    spec: ThumbnailSpec = .current,
    editVersion: Int64 = 0,
    fileSize: Int64 = 100,
    lastAccess: Int64
) throws -> ThumbnailCacheEntry {
    try ThumbnailCacheEntry(
        key: key,
        itemID: itemID,
        spec: spec,
        editVersion: editVersion,
        fileSize: fileSize,
        lastAccess: lastAccess
    )
}

@Test func thumbnailKeyIsDeterministicLowercaseHexAndSharded() throws {
    let key = try makeKey()
    #expect(key.hex.count == 64)
    #expect(key.hex == key.hex.lowercased())
    #expect(key.hex.allSatisfy { scalar in
        (scalar >= "0" && scalar <= "9") || (scalar >= "a" && scalar <= "f")
    })
    let first = String(key.hex.prefix(2))
    let second = String(key.hex.dropFirst(2).prefix(2))
    #expect(key.relativePath == "thumbs/\(first)/\(second)/\(key.hex).jpg")

    let same = try makeKey()
    #expect(same == key)
    #expect(same.relativePath == key.relativePath)
    #expect(key.hex == "a5cf98e2050a719962f8cc0f27f9ac8a39b4ce9958ce90d8e734f701914dbdeb")
}

@Test func thumbnailKeyChangesForEveryIdentityEditAndSpecField() throws {
    let base = try makeKey()
    let others = try [
        makeKey(volumeID: 2),
        makeKey(path: "Library/Photos/IMG_0002.JPG"),
        makeKey(fileSize: 1_235),
        makeKey(modifiedAt: 1_700_000_000_001),
        makeKey(editVersion: 1),
        makeKey(spec: ThumbnailSpec(
            version: 1,
            format: .jpegBaseline,
            maxPixelSize: 1024,
            jpegQuality: 0.8,
            rendererVersion: 1
        )),
        makeKey(spec: ThumbnailSpec(
            version: 1,
            format: .jpegBaseline,
            maxPixelSize: 512,
            jpegQuality: 0.85,
            rendererVersion: 1
        )),
        makeKey(spec: ThumbnailSpec(
            version: 1,
            format: .jpegBaseline,
            maxPixelSize: 512,
            jpegQuality: 0.8,
            rendererVersion: 2
        )),
        makeKey(spec: ThumbnailSpec(
            version: 2,
            format: .jpegBaseline,
            maxPixelSize: 512,
            jpegQuality: 0.8,
            rendererVersion: 1
        )),
    ]
    for other in others {
        #expect(other != base)
    }
    #expect(Set(others.map(\.hex)).count == others.count)
}

@Test func thumbnailKeyUsesCanonicalPathSpelling() throws {
    let composed = try makeKey(path: "Café/Photo.JPG")
    let decomposed = try makeKey(path: "Cafe\u{0301}/photo.jpg")
    let uppercased = try makeKey(path: "CAFÉ/PHOTO.JPG")
    #expect(composed == decomposed)
    #expect(composed == uppercased)
    #expect(composed != (try makeKey(path: "Café/Other.JPG")))
}

@Test func thumbnailValueObjectsRejectInvalidInput() throws {
    let validSpec = ThumbnailSpec.current
    #expect(throws: CatalogError.invalidThumbnailSpec) {
        _ = try ThumbnailSpec(
            version: 0,
            format: .jpegBaseline,
            maxPixelSize: 512,
            jpegQuality: 0.8,
            rendererVersion: 1
        )
    }
    #expect(throws: CatalogError.invalidThumbnailSpec) {
        _ = try ThumbnailSpec(
            version: 1,
            format: .jpegBaseline,
            maxPixelSize: 0,
            jpegQuality: 0.8,
            rendererVersion: 1
        )
    }
    #expect(throws: CatalogError.invalidThumbnailSpec) {
        _ = try ThumbnailSpec(
            version: 1,
            format: .jpegBaseline,
            maxPixelSize: 512,
            jpegQuality: .nan,
            rendererVersion: 1
        )
    }
    #expect(throws: CatalogError.invalidThumbnailSpec) {
        _ = try ThumbnailSpec(
            version: 1,
            format: .jpegBaseline,
            maxPixelSize: 512,
            jpegQuality: 1.1,
            rendererVersion: 1
        )
    }
    #expect(throws: CatalogError.invalidThumbnailSpec) {
        _ = try ThumbnailSpec(
            version: 1,
            format: .jpegBaseline,
            maxPixelSize: 512,
            jpegQuality: 0.8,
            rendererVersion: 0
        )
    }
    #expect(throws: CatalogError.invalidThumbnailSpec) {
        _ = try ThumbnailSpec(
            version: 1,
            format: .jpegBaseline,
            maxPixelSize: 16_385,
            jpegQuality: 0.8,
            rendererVersion: 1
        )
    }
    #expect(throws: CatalogError.invalidThumbnailSpec) {
        _ = try ThumbnailSpec(
            version: 1,
            format: .jpegBaseline,
            maxPixelSize: 512,
            jpegQuality: -0.1,
            rendererVersion: 1
        )
    }
    #expect(throws: CatalogError.invalidThumbnailSpec) {
        _ = try ThumbnailSpec(
            version: 1,
            format: .jpegBaseline,
            maxPixelSize: 512,
            jpegQuality: .infinity,
            rendererVersion: 1
        )
    }

    let positiveZero = try ThumbnailSpec(
        version: 1,
        format: .jpegBaseline,
        maxPixelSize: 512,
        jpegQuality: 0.0,
        rendererVersion: 1
    )
    let negativeZero = try ThumbnailSpec(
        version: 1,
        format: .jpegBaseline,
        maxPixelSize: 512,
        jpegQuality: -0.0,
        rendererVersion: 1
    )
    #expect(positiveZero == negativeZero)
    #expect(try makeKey(spec: positiveZero) == makeKey(spec: negativeZero))

    #expect(throws: CatalogError.invalidThumbnailKey) {
        _ = try ThumbnailKey(hex: String(repeating: "A", count: 64))
    }
    #expect(throws: CatalogError.invalidThumbnailKey) {
        _ = try ThumbnailKey(hex: String(repeating: "a", count: 63))
    }
    #expect(throws: CatalogError.invalidThumbnailKey) {
        _ = try ThumbnailKey(hex: String(repeating: "g", count: 64))
    }
    #expect(throws: CatalogError.invalidThumbnailKey) {
        _ = try makeKey(volumeID: 0)
    }
    #expect(throws: CatalogError.invalidThumbnailKey) {
        _ = try makeKey(fileSize: -1)
    }
    #expect(throws: CatalogError.invalidThumbnailKey) {
        _ = try makeKey(editVersion: -1)
    }

    let key = try ThumbnailKey(hex: validHexA)
    #expect(throws: CatalogError.invalidThumbnailCacheEntry) {
        _ = try ThumbnailCacheEntry(
            key: key, itemID: 0, spec: .current, editVersion: 0, fileSize: 100, lastAccess: 0
        )
    }
    #expect(throws: CatalogError.invalidThumbnailCacheEntry) {
        _ = try ThumbnailCacheEntry(
            key: key, itemID: -1, spec: .current, editVersion: 0, fileSize: 100, lastAccess: 0
        )
    }
    #expect(throws: CatalogError.invalidThumbnailCacheEntry) {
        _ = try ThumbnailCacheEntry(
            key: key, itemID: 1, spec: .current, editVersion: -1, fileSize: 100, lastAccess: 0
        )
    }
    #expect(throws: CatalogError.invalidThumbnailCacheEntry) {
        _ = try ThumbnailCacheEntry(
            key: key, itemID: 1, spec: .current, editVersion: 0, fileSize: 0, lastAccess: 0
        )
    }
    #expect(throws: CatalogError.invalidThumbnailCacheEntry) {
        _ = try ThumbnailCacheEntry(
            key: key, itemID: 1, spec: .current, editVersion: 0, fileSize: 100, lastAccess: -1
        )
    }
    let entry = try ThumbnailCacheEntry(
        key: key, itemID: 7, spec: .current, editVersion: 3, fileSize: 100, lastAccess: 9
    )
    #expect(entry.itemID == 7)
    #expect(entry.spec == .current)
    #expect(entry.editVersion == 3)
    #expect(entry.fileSize == 100)
    #expect(entry.lastAccess == 9)
    #expect(throws: CatalogError.invalidThumbnailCacheBudget) {
        _ = try ThumbnailCacheBudget(highWaterBytes: 100, lowWaterBytes: -1)
    }
    #expect(throws: CatalogError.invalidThumbnailCacheBudget) {
        _ = try ThumbnailCacheBudget(highWaterBytes: 100, lowWaterBytes: 100)
    }
    #expect(throws: CatalogError.invalidThumbnailCacheBudget) {
        _ = try ThumbnailCacheBudget(highWaterBytes: 0, lowWaterBytes: 0)
    }
    #expect(throws: CatalogError.invalidThumbnailCacheBudget) {
        _ = try ThumbnailCacheBudget(highWaterBytes: 100, lowWaterBytes: 200)
    }
    _ = validSpec
}

@Test func cleanupStartsAboveTheHighMarkAndRunsToTheLowMark() throws {
    let budget = try ThumbnailCacheBudget(highWaterBytes: 300, lowWaterBytes: 150)
    #expect(!budget.needsCleanup(totalBytes: 300))
    #expect(budget.needsCleanup(totalBytes: 301))
    #expect(budget.needsCleanup(totalBytes: 151, alreadyCleaning: true))
    #expect(!budget.needsCleanup(totalBytes: 150, alreadyCleaning: true))
}

@Test func evictionBatchTakesTheOldestEntriesDownToTheLowMark() throws {
    let entries = try (1...4).map { number in
        try entry(
            key: try ThumbnailKey(hex: String(repeating: "\(number)", count: 64)),
            itemID: Int64(number),
            fileSize: 100,
            lastAccess: Int64(number)
        )
    }
    let budget = try ThumbnailCacheBudget(highWaterBytes: 350, lowWaterBytes: 250)
    #expect(
        ThumbnailCacheEviction.nextBatch(oldestEntries: entries, totalBytes: 400, budget: budget)
            == [entries[0].key, entries[1].key]
    )
    #expect(
        ThumbnailCacheEviction.nextBatch(oldestEntries: entries, totalBytes: 250, budget: budget)
            .isEmpty
    )
    #expect(
        ThumbnailCacheEviction.nextBatch(oldestEntries: [], totalBytes: 400, budget: budget)
            .isEmpty
    )
}

@Test func evictionBatchIsLimitedHoweverFullTheCacheIs() throws {
    let entries = try (1...100).map { number in
        try entry(
            key: try makeKey(path: "Library/\(number).jpg"),
            itemID: Int64(number),
            lastAccess: Int64(number)
        )
    }
    let budget = try ThumbnailCacheBudget(highWaterBytes: 1, lowWaterBytes: 0)
    #expect(
        ThumbnailCacheEviction.nextBatch(
            oldestEntries: entries, totalBytes: 1_000_000, budget: budget
        ) == entries.prefix(ThumbnailCacheEviction.batchSize).map(\.key)
    )
}

@Test func thumbnailKeyHandlesDelimiterCharactersInPaths() throws {
    let plain = try makeKey(path: "Library/A:1=2|3.jpg")
    let newline = try makeKey(path: "Library/A:1=2|3.jpg\n")
    #expect(plain != newline)
    #expect(plain.hex.count == 64)
    #expect(newline.hex.count == 64)
}
