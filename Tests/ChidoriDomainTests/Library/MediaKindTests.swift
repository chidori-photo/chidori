import Testing
@testable import ChidoriDomain

@Test func mediaKindsMatchDecision0001() {
    #expect(MediaKind.allCases == [.photo, .video, .unsupported])
    #expect(MediaKind.allCases.map(\.rawValue) == ["photo", "video", "unsupported"])
}
