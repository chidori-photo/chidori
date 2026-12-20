import Testing
@testable import ChidoriDomain

@Test func networkIdentityNormalizesServerAndShare() {
    let identity = VolumeIdentity(networkServer: "NAS.LOCAL", share: "Photos")
    #expect(identity?.kind == .network)
    #expect(identity?.canonicalKey == "nas.local/photos")
    #expect(identity == VolumeIdentity(networkServer: "nas.local", share: "photos"))
}

@Test func networkIdentityMatchesUnicodeNormalization() {
    let nfc = VolumeIdentity(networkServer: "Café", share: "Photos")
    let nfd = VolumeIdentity(networkServer: "Cafe\u{0301}", share: "photos")
    #expect(nfc?.canonicalKey == "café/photos")
    #expect(nfc?.canonicalKey == nfd?.canonicalKey)
}

@Test func networkIdentityRejectsInvalidComponents() {
    #expect(VolumeIdentity(networkServer: "", share: "photos") == nil)
    #expect(VolumeIdentity(networkServer: "nas", share: "") == nil)
    #expect(VolumeIdentity(networkServer: "nas/share", share: "photos") == nil)
    #expect(VolumeIdentity(networkServer: "nas", share: "pho/tos") == nil)
    #expect(VolumeIdentity(networkServer: "nas\u{0}", share: "photos") == nil)
    #expect(VolumeIdentity(networkServer: "nas", share: "photos\u{0}") == nil)
}

@Test func localIdentityUsesNormalizedUUID() {
    let identity = VolumeIdentity(localUUID: "A1B2-C3D4")
    #expect(identity?.kind == .local)
    #expect(identity?.canonicalKey == "a1b2-c3d4")
    #expect(VolumeIdentity(localUUID: "") == nil)
    #expect(VolumeIdentity(localUUID: "a/b") == nil)
    #expect(VolumeIdentity(localUUID: "a\u{0}b") == nil)
}
