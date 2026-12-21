import Testing
@testable import ChidoriDomain

@Test func photoOrientationCoversExifValuesOneThroughEight() {
    #expect(PhotoOrientation.allCases.map(\.rawValue) == Array(1...8))
    #expect(PhotoOrientation(rawValue: 0) == nil)
    #expect(PhotoOrientation(rawValue: 9) == nil)
    #expect(PhotoOrientation(rawValue: 6) == .right)
}

@Test func photoMetadataAcceptsValidValuesAndRejectsNegativeDimensions() throws {
    let metadata = try PhotoMetadata(
        captureDate: 1_700_000_000_000,
        width: 4000,
        height: 3000,
        orientation: .right
    )
    #expect(metadata.captureDate == 1_700_000_000_000)
    #expect(metadata.width == 4000)
    #expect(metadata.height == 3000)
    #expect(metadata.orientation == .right)

    let empty = try PhotoMetadata()
    #expect(empty.captureDate == nil)
    #expect(empty.width == nil)
    #expect(empty.height == nil)
    #expect(empty.orientation == nil)

    #expect(throws: CatalogError.invalidTechnicalMetadata) {
        _ = try PhotoMetadata(width: -1)
    }
    #expect(throws: CatalogError.invalidTechnicalMetadata) {
        _ = try PhotoMetadata(height: -1)
    }
}

@Test func videoMetadataAcceptsValidValuesAndRejectsInvalidValues() throws {
    let metadata = try VideoMetadata(
        captureDate: 1_700_000_000_000,
        width: 1920,
        height: 1080,
        durationMilliseconds: 12_345,
        codec: "h264"
    )
    #expect(metadata.durationMilliseconds == 12_345)
    #expect(metadata.codec == "h264")

    #expect(throws: CatalogError.invalidTechnicalMetadata) {
        _ = try VideoMetadata(width: -1)
    }
    #expect(throws: CatalogError.invalidTechnicalMetadata) {
        _ = try VideoMetadata(height: -1)
    }
    #expect(throws: CatalogError.invalidTechnicalMetadata) {
        _ = try VideoMetadata(durationMilliseconds: -1)
    }
    #expect(throws: CatalogError.invalidTechnicalMetadata) {
        _ = try VideoMetadata(codec: "")
    }
    #expect(throws: CatalogError.invalidTechnicalMetadata) {
        _ = try VideoMetadata(codec: " ")
    }
    #expect(throws: CatalogError.invalidTechnicalMetadata) {
        _ = try VideoMetadata(codec: "h264\n")
    }
    #expect(throws: CatalogError.invalidTechnicalMetadata) {
        _ = try VideoMetadata(codec: "h264\u{0007}")
    }
    #expect(throws: CatalogError.invalidTechnicalMetadata) {
        _ = try VideoMetadata(codec: String(repeating: "a", count: 65))
    }
    let vp9 = try VideoMetadata(codec: "vp9")
    #expect(vp9.codec == "vp9")
}
