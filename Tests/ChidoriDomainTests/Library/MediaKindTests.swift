import Testing
@testable import ChidoriDomain

@Test func mediaKindsMatchDecision0001() {
    #expect(MediaKind.allCases == [.photo, .video, .unsupported])
    #expect(MediaKind.allCases.map(\.rawValue) == ["photo", "video", "unsupported"])
}

/// Covers "Files that chidori can't show get no keywords" in features/labeling/keywords.feature.
@Test func onlyPhotosAndVideosCanGetKeywords() {
    #expect(MediaKind.allCases.filter(\.canGetKeywords) == [.photo, .video])
}
