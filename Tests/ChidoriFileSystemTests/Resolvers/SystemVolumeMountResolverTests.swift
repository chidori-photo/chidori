import Foundation
import Testing
import ChidoriDomain
import ChidoriServices
import TestSupport
@testable import ChidoriFileSystem

@Test func networkIdentityParsesRemountURL() throws {
    let url = try #require(URL(string: "smb://nas.local/Photos"))
    let identity = try #require(SystemVolumeMountResolver.networkIdentity(fromRemountURL: url))
    let expected = try #require(VolumeIdentity(networkServer: "nas.local", share: "Photos"))
    #expect(identity == expected)
    let differentCase = try #require(VolumeIdentity(networkServer: "NAS.LOCAL", share: "photos"))
    #expect(identity.canonicalKey == differentCase.canonicalKey)
    let spelledURL = try #require(URL(string: "smb://Server.local/Some%20Share"))
    #expect(SystemVolumeMountResolver.networkIdentity(fromRemountURL: spelledURL)?.displayName
        == "Server.local/Some Share")

    let spacedURL = try #require(URL(string: "smb://nas.local/My%20Share"))
    let spacedIdentity = try #require(SystemVolumeMountResolver.networkIdentity(fromRemountURL: spacedURL))
    let spacedExpected = try #require(VolumeIdentity(networkServer: "nas.local", share: "My Share"))
    #expect(spacedIdentity == spacedExpected)

    let userInfoURL = try #require(URL(string: "smb://someone@nas.local/Photos/"))
    let userInfoIdentity = try #require(
        SystemVolumeMountResolver.networkIdentity(fromRemountURL: userInfoURL)
    )
    #expect(userInfoIdentity == expected)
}

@Test func networkIdentityStripsIPv6BracketsAndZoneAndRequiresSMB() throws {
    let bracketed = try #require(URL(string: "smb://[fe80::1]/Photos"))
    let expected = try #require(VolumeIdentity(networkServer: "fe80::1", share: "Photos"))
    #expect(SystemVolumeMountResolver.networkIdentity(fromRemountURL: bracketed) == expected)

    let zoned = try #require(URL(string: "smb://[fe80::1%25en0]/Photos"))
    #expect(SystemVolumeMountResolver.networkIdentity(fromRemountURL: zoned) == expected)

    let afp = try #require(URL(string: "afp://nas.local/Photos"))
    #expect(SystemVolumeMountResolver.networkIdentity(fromRemountURL: afp) == nil)
    let nfs = try #require(URL(string: "nfs://nas.local/Photos"))
    #expect(SystemVolumeMountResolver.networkIdentity(fromRemountURL: nfs) == nil)
    let fileURL = try #require(URL(string: "file://nas.local/Photos"))
    #expect(SystemVolumeMountResolver.networkIdentity(fromRemountURL: fileURL) == nil)
}

@Test func networkIdentityRejectsMissingHostOrShare() throws {
    let missingShare = try #require(URL(string: "smb://nas.local/"))
    #expect(SystemVolumeMountResolver.networkIdentity(fromRemountURL: missingShare) == nil)
    let localURL = try #require(URL(string: "file:///tmp"))
    #expect(SystemVolumeMountResolver.networkIdentity(fromRemountURL: localURL) == nil)
}

@Test func resolverMatchesSyntheticNetworkAndLocalMounts() throws {
    let networkIdentity = try #require(VolumeIdentity(networkServer: "nas.local", share: "Photos"))
    let networkVolume = Volume(id: 1, identity: networkIdentity)
    let remountURL = try #require(URL(string: "smb://user@nas.local/Photos"))
    let mounted = [
        SystemVolumeMountResolver.MountedVolumeInfo(
            path: "/Volumes/Other",
            remountURL: URL(string: "smb://nas.local/Other"),
            uuid: nil
        ),
        SystemVolumeMountResolver.MountedVolumeInfo(
            path: "/Volumes/Photos",
            remountURL: remountURL,
            uuid: nil
        ),
    ]
    #expect(
        SystemVolumeMountResolver.mountPath(for: networkVolume, among: mounted)
            == "/Volumes/Photos"
    )

    let uuid = "A1B2C3D4-E5F6-4789-9ABC-DEF012345678"
    let localVolume = Volume(
        id: 2,
        identity: try #require(VolumeIdentity(localUUID: uuid))
    )
    let localMounted = [
        SystemVolumeMountResolver.MountedVolumeInfo(
            path: "/Volumes/Local",
            remountURL: nil,
            uuid: uuid.lowercased()
        ),
    ]
    #expect(
        SystemVolumeMountResolver.mountPath(for: localVolume, among: localMounted)
            == "/Volumes/Local"
    )

    let missingVolume = Volume(
        id: 3,
        identity: try #require(VolumeIdentity(networkServer: "unmounted.invalid", share: "Nowhere"))
    )
    #expect(SystemVolumeMountResolver.mountPath(for: missingVolume, among: mounted) == nil)
}

@Test func localVolumeStillMatchesMountWithUUIDAndSMBRemountURL() throws {
    let uuid = "A1B2C3D4-E5F6-4789-9ABC-DEF012345678"
    let localVolume = Volume(
        id: 1,
        identity: try #require(VolumeIdentity(localUUID: uuid))
    )
    let mounted = [
        SystemVolumeMountResolver.MountedVolumeInfo(
            path: "/Volumes/Both",
            remountURL: URL(string: "smb://nas.local/Share"),
            uuid: uuid
        ),
    ]
    #expect(
        SystemVolumeMountResolver.mountPath(for: localVolume, among: mounted)
            == "/Volumes/Both"
    )
}

@Test func resolverFindsMountedBootVolumeByUUID() throws {
    let mountedVolumes = SystemVolumeMountResolver.systemMountedVolumes()
    let boot = try #require(mountedVolumes.first(where: { $0.path == "/" }))
    let uuid = try #require(boot.uuid)
    let identity = try #require(VolumeIdentity(localUUID: uuid))
    let volume = Volume(id: 1, identity: identity)
    #expect(SystemVolumeMountResolver().mountPath(for: volume) == "/")
}

/// What every `VolumeMountResolver` does with a volume that it finds at `path`.
private func assertMountResolverContract(
    _ resolver: any VolumeMountResolver, finds identity: VolumeIdentity, at path: String
) throws {
    #expect(resolver.mountPath(for: Volume(id: 1, identity: identity)) == path)
    #expect(resolver.mountPath(for: Volume(id: 2, identity: identity)) == path, "the catalog's ID doesn't matter")
    let other = try #require(VolumeIdentity(networkServer: "unmounted.invalid", share: "Nowhere"))
    #expect(resolver.mountPath(for: Volume(id: 1, identity: other)) == nil)
}

/// The volume with this Mac's system is the only one that is always there.
@Test func theSystemMountResolverSatisfiesTheContract() throws {
    let boot = SystemVolumeMountResolver.systemMountedVolumes().first { $0.path == "/" }
    let uuid = try #require(boot?.uuid)
    for spelling in [uuid.lowercased(), uuid.uppercased()] {
        try assertMountResolverContract(
            SystemVolumeMountResolver(), finds: #require(VolumeIdentity(localUUID: spelling)), at: "/")
    }
}

@Test func theFakeMountResolverSatisfiesTheContract() throws {
    let share = try #require(VolumeIdentity(networkServer: "nas.local", share: "Photos"))
    let resolver = FakeMountResolver(path: "/Volumes/Photos", of: share)
    for (server, name) in [("nas.local", "Photos"), ("NAS.LOCAL", "photos")] {
        try assertMountResolverContract(
            resolver, finds: #require(VolumeIdentity(networkServer: server, share: name)), at: "/Volumes/Photos")
    }
}
