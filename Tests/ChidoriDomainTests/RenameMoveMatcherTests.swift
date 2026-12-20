import Testing
@testable import ChidoriDomain

private func fingerprint(_ char: Character, size: Int64 = 100) throws -> ContentFingerprint {
    try ContentFingerprint(fileSize: size, sha256: String(repeating: String(char), count: 64))
}

@Test func matcherPairsUnambiguousOneToOneFingerprints() throws {
    let fpA = try fingerprint("a")
    let fpB = try fingerprint("b")
    let fpC = try fingerprint("c")
    let missing = [
        try MissingMediaCandidate(itemID: 3, fileSize: 100, fingerprint: fpC),
        try MissingMediaCandidate(itemID: 1, fileSize: 100, fingerprint: fpA),
        try MissingMediaCandidate(itemID: 2, fileSize: 100, fingerprint: fpB),
    ]
    let newPaths = [
        try NewPathCandidate(path: try RelativePath("Library/New/a.jpg"), fileSize: 100, fingerprint: fpA),
        try NewPathCandidate(path: try RelativePath("Library/New/b.jpg"), fileSize: 100, fingerprint: fpB),
    ]
    let matches = try RenameMoveMatcher.match(missingItems: missing, newPaths: newPaths)
    #expect(matches == [
        RenameMoveMatch(itemID: 1, newPath: try RelativePath("Library/New/a.jpg")),
        RenameMoveMatch(itemID: 2, newPath: try RelativePath("Library/New/b.jpg")),
    ])
}

@Test func matcherRefusesAmbiguousDuplicatesMissingFingerprintsAndSizeMismatches() throws {
    let fpA = try fingerprint("a")
    let fpB = try fingerprint("b")
    let fpC = try fingerprint("c", size: 100)
    let otherSize = try fingerprint("c", size: 200)

    // Two missing items with identical content and one new path: ambiguous.
    let duplicateMissing = [
        try MissingMediaCandidate(itemID: 1, fileSize: 100, fingerprint: fpA),
        try MissingMediaCandidate(itemID: 2, fileSize: 100, fingerprint: fpA),
    ]
    #expect(try RenameMoveMatcher.match(
        missingItems: duplicateMissing,
        newPaths: [try NewPathCandidate(path: try RelativePath("Library/a.jpg"), fileSize: 100, fingerprint: fpA)]
    ).isEmpty)

    // One missing item and two new paths with identical content: ambiguous.
    #expect(try RenameMoveMatcher.match(
        missingItems: [try MissingMediaCandidate(itemID: 1, fileSize: 100, fingerprint: fpB)],
        newPaths: [
            try NewPathCandidate(path: try RelativePath("Library/b1.jpg"), fileSize: 100, fingerprint: fpB),
            try NewPathCandidate(path: try RelativePath("Library/b2.jpg"), fileSize: 100, fingerprint: fpB),
        ]
    ).isEmpty)

    // Missing fingerprint on either side, or a different size, never matches.
    #expect(try RenameMoveMatcher.match(
        missingItems: [try MissingMediaCandidate(itemID: 1, fileSize: 100, fingerprint: nil)],
        newPaths: [try NewPathCandidate(path: try RelativePath("Library/x.jpg"), fileSize: 100, fingerprint: fpC)]
    ).isEmpty)
    #expect(try RenameMoveMatcher.match(
        missingItems: [try MissingMediaCandidate(itemID: 1, fileSize: 100, fingerprint: fpC)],
        newPaths: [try NewPathCandidate(path: try RelativePath("Library/x.jpg"), fileSize: 100, fingerprint: nil)]
    ).isEmpty)
    #expect(try RenameMoveMatcher.match(
        missingItems: [try MissingMediaCandidate(itemID: 1, fileSize: 100, fingerprint: fpC)],
        newPaths: [try NewPathCandidate(path: try RelativePath("Library/x.jpg"), fileSize: 200, fingerprint: otherSize)]
    ).isEmpty)
}

@Test func matcherRejectsDuplicateItemIDsAndNewPaths() throws {
    let fp = try fingerprint("a")
    #expect(throws: CatalogError.invalidFingerprintMatch) {
        _ = try RenameMoveMatcher.match(
            missingItems: [
                try MissingMediaCandidate(itemID: 1, fileSize: 100, fingerprint: fp),
                try MissingMediaCandidate(itemID: 1, fileSize: 100, fingerprint: nil),
            ],
            newPaths: []
        )
    }
    #expect(throws: CatalogError.invalidFingerprintMatch) {
        _ = try RenameMoveMatcher.match(
            missingItems: [],
            newPaths: [
                try NewPathCandidate(path: try RelativePath("Library/A.jpg"), fileSize: 100, fingerprint: fp),
                try NewPathCandidate(path: try RelativePath("Library/a.jpg"), fileSize: 100, fingerprint: fp),
            ]
        )
    }
}

@Test func candidateValidationRejectsInvalidIdentitySizeOrFingerprintSize() throws {
    let fp = try fingerprint("a", size: 100)
    #expect(throws: CatalogError.invalidMediaItem) {
        _ = try MissingMediaCandidate(itemID: 0, fileSize: 100, fingerprint: nil)
    }
    #expect(throws: CatalogError.invalidMediaItem) {
        _ = try MissingMediaCandidate(itemID: 1, fileSize: -1, fingerprint: nil)
    }
    #expect(throws: CatalogError.invalidContentFingerprint) {
        _ = try MissingMediaCandidate(itemID: 1, fileSize: 99, fingerprint: fp)
    }
    #expect(throws: CatalogError.invalidContentFingerprint) {
        _ = try NewPathCandidate(path: try RelativePath("Library/a.jpg"), fileSize: -1, fingerprint: nil)
    }
    #expect(throws: CatalogError.invalidContentFingerprint) {
        _ = try NewPathCandidate(path: try RelativePath("Library/a.jpg"), fileSize: 99, fingerprint: fp)
    }
}
