import Foundation
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriFileSystem

@Test func networkIdentityParsesRemountURL() throws {
    let url = try #require(URL(string: "smb://nas.local/Photos"))
    let identity = try #require(SystemVolumeMountResolver.networkIdentity(fromRemountURL: url))
    let expected = try #require(VolumeIdentity(networkServer: "nas.local", share: "Photos"))
    #expect(identity == expected)
    let differentCase = try #require(VolumeIdentity(networkServer: "NAS.LOCAL", share: "photos"))
    #expect(identity.canonicalKey == differentCase.canonicalKey)

    let spacedURL = try #require(URL(string: "smb://nas.local/My%20Share"))
    let spacedIdentity = try #require(SystemVolumeMountResolver.networkIdentity(fromRemountURL: spacedURL))
    let spacedExpected = try #require(VolumeIdentity(networkServer: "nas.local", share: "My Share"))
    #expect(spacedIdentity == spacedExpected)
}

@Test func networkIdentityRejectsMissingHostOrShare() throws {
    let missingShare = try #require(URL(string: "smb://nas.local/"))
    #expect(SystemVolumeMountResolver.networkIdentity(fromRemountURL: missingShare) == nil)
    let localURL = try #require(URL(string: "file:///tmp"))
    #expect(SystemVolumeMountResolver.networkIdentity(fromRemountURL: localURL) == nil)
}

@Test func resolverReturnsNilForUnknownUnmountedVolume() throws {
    let identity = try #require(VolumeIdentity(networkServer: "unmounted.invalid", share: "Nowhere"))
    let volume = Volume(id: 99, identity: identity)
    #expect(SystemVolumeMountResolver().mountPath(for: volume) == nil)
}
