// Covers features/catalog/volume-identity.feature.
import Testing
@testable import ChidoriDomain

@Test func networkIdentityNormalizesServerAndShare() {
    let identity = VolumeIdentity(networkServer: "NAS.LOCAL", share: "Photos")
    #expect(identity?.kind == .network)
    #expect(identity?.canonicalKey == "nas.local/photos")
    #expect(identity == VolumeIdentity(networkServer: "nas.local", share: "photos"))
}

/// Only for showing it: the same share in another spelling is the same volume.
@Test func networkIdentityKeepsItsSpellingButComparesWithoutIt() throws {
    let spelled = try #require(VolumeIdentity(networkServer: "NAS.local", share: "Photos"))
    let other = try #require(VolumeIdentity(networkServer: "nas.local", share: "photos"))
    #expect(spelled.displayName == "NAS.local/Photos")
    #expect(other.displayName == "nas.local/photos")
    #expect(spelled == other)
    #expect(spelled.hashValue == other.hashValue)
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
    let upper = "A1B2C3D4-E5F6-4789-9ABC-DEF012345678"
    let identity = VolumeIdentity(localUUID: upper)
    #expect(identity?.kind == .local)
    #expect(identity?.canonicalKey == upper.lowercased())
    #expect(VolumeIdentity(localUUID: upper.lowercased()) == identity)
    #expect(VolumeIdentity(localUUID: "") == nil)
    #expect(VolumeIdentity(localUUID: "not-a-uuid") == nil)
    #expect(VolumeIdentity(localUUID: "A1B2-C3D4") == nil)
    #expect(VolumeIdentity(localUUID: "a/b") == nil)
    #expect(VolumeIdentity(localUUID: "a\u{0}b") == nil)
}

@Test func differentVolumesAreNotEqualEvenWithTheSameKind() {
    let photos = VolumeIdentity(networkServer: "nas.local", share: "photos")
    let otherShare = VolumeIdentity(networkServer: "nas.local", share: "archive")
    let otherServer = VolumeIdentity(networkServer: "other.local", share: "photos")
    #expect(photos != otherShare)
    #expect(photos != otherServer)

    let local = "A1B2C3D4-E5F6-4789-9ABC-DEF012345678"
    let otherLocal = "B1B2C3D4-E5F6-4789-9ABC-DEF012345678"
    #expect(VolumeIdentity(localUUID: local) != VolumeIdentity(localUUID: otherLocal))
    #expect(VolumeIdentity(localUUID: local) != photos)
}
