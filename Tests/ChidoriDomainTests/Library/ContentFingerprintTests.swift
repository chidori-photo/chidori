import Testing
@testable import ChidoriDomain

private let validSha256 = String(repeating: "a", count: 64)

@Test func contentFingerprintStoresSizeAndLowercaseSha256() throws {
    let fingerprint = try ContentFingerprint(fileSize: 1234, sha256: validSha256)
    #expect(fingerprint.fileSize == 1234)
    #expect(fingerprint.sha256 == validSha256)

    let zero = try ContentFingerprint(fileSize: 0, sha256: validSha256)
    #expect(zero.fileSize == 0)
}

@Test func contentFingerprintRejectsInvalidSizeOrHashEncoding() {
    #expect(throws: CatalogError.invalidContentFingerprint) {
        _ = try ContentFingerprint(fileSize: -1, sha256: validSha256)
    }
    #expect(throws: CatalogError.invalidContentFingerprint) {
        _ = try ContentFingerprint(fileSize: 1, sha256: String(repeating: "a", count: 63))
    }
    #expect(throws: CatalogError.invalidContentFingerprint) {
        _ = try ContentFingerprint(fileSize: 1, sha256: String(repeating: "a", count: 65))
    }
    #expect(throws: CatalogError.invalidContentFingerprint) {
        _ = try ContentFingerprint(fileSize: 1, sha256: String(repeating: "A", count: 64))
    }
    #expect(throws: CatalogError.invalidContentFingerprint) {
        _ = try ContentFingerprint(fileSize: 1, sha256: String(repeating: "g", count: 64))
    }
}
