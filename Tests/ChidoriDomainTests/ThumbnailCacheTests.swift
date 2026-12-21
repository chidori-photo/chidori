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
    fileSize: Int64 = 100,
    lastAccess: Int64
) throws -> ThumbnailCacheEntry {
    try ThumbnailCacheEntry(
        key: key,
        itemID: itemID,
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
        _ = try ThumbnailCacheEntry(key: key, itemID: 0, fileSize: 100, lastAccess: 0)
    }
    #expect(throws: CatalogError.invalidThumbnailCacheEntry) {
        _ = try ThumbnailCacheEntry(key: key, itemID: 1, fileSize: 0, lastAccess: 0)
    }
    #expect(throws: CatalogError.invalidThumbnailCacheEntry) {
        _ = try ThumbnailCacheEntry(key: key, itemID: 1, fileSize: 100, lastAccess: -1)
    }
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

@Test func lruEvictionIsInactiveAtHighThresholdAndStopsAtLowThreshold() throws {
    let keys = try [validHexA, validHexB, String(repeating: "c", count: 64)].map {
        try ThumbnailKey(hex: $0)
    }
    let entries = try [
        entry(key: keys[0], itemID: 1, fileSize: 100, lastAccess: 100),
        entry(key: keys[1], itemID: 2, fileSize: 100, lastAccess: 300),
        entry(key: keys[2], itemID: 3, fileSize: 100, lastAccess: 200),
    ]
    let atHigh = try ThumbnailCacheBudget(highWaterBytes: 300, lowWaterBytes: 150)
    #expect(try ThumbnailCacheEviction.evictionPlan(entries: entries, budget: atHigh).isEmpty)

    let overHigh = try ThumbnailCacheBudget(highWaterBytes: 250, lowWaterBytes: 100)
    #expect(
        try ThumbnailCacheEviction.evictionPlan(entries: entries, budget: overHigh)
            == [keys[0], keys[2]]
    )
}

@Test func lruEvictionBreaksAccessTiesByKeyAndCanEvictASingleLargeEntry() throws {
    let lowKey = try ThumbnailKey(hex: String(repeating: "1", count: 64))
    let highKey = try ThumbnailKey(hex: String(repeating: "f", count: 64))
    let entries = try [
        entry(key: highKey, itemID: 1, fileSize: 100, lastAccess: 50),
        entry(key: lowKey, itemID: 2, fileSize: 100, lastAccess: 50),
    ]
    let budget = try ThumbnailCacheBudget(highWaterBytes: 150, lowWaterBytes: 100)
    #expect(
        try ThumbnailCacheEviction.evictionPlan(entries: entries, budget: budget)
            == [lowKey]
    )

    let large = try entry(key: lowKey, itemID: 3, fileSize: 500, lastAccess: 1)
    let largeBudget = try ThumbnailCacheBudget(highWaterBytes: 400, lowWaterBytes: 50)
    #expect(
        try ThumbnailCacheEviction.evictionPlan(entries: [large], budget: largeBudget)
            == [lowKey]
    )
    let empty = try ThumbnailCacheEviction.evictionPlan(entries: [], budget: largeBudget)
    #expect(empty.isEmpty)
}

@Test func lruEvictionRejectsDuplicateKeysAndOverflow() throws {
    let key = try ThumbnailKey(hex: validHexA)
    let budget = try ThumbnailCacheBudget(highWaterBytes: 1000, lowWaterBytes: 500)
    let duplicate = try [
        entry(key: key, itemID: 1, fileSize: 100, lastAccess: 1),
        entry(key: key, itemID: 2, fileSize: 100, lastAccess: 2),
    ]
    #expect(throws: CatalogError.invalidThumbnailCacheEntry) {
        _ = try ThumbnailCacheEviction.evictionPlan(entries: duplicate, budget: budget)
    }
    let key2 = try ThumbnailKey(hex: validHexB)
    let overflow = try [
        entry(key: key, itemID: 1, fileSize: Int64.max, lastAccess: 1),
        entry(key: key2, itemID: 2, fileSize: 1, lastAccess: 2),
    ]
    #expect(throws: CatalogError.invalidThumbnailCacheEntry) {
        _ = try ThumbnailCacheEviction.evictionPlan(entries: overflow, budget: budget)
    }
}
