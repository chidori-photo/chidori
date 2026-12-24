import Foundation
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriFileSystem

private let networkIdentity = VolumeIdentity(networkServer: "nas.local", share: "Photos")!
private let innerIdentity = VolumeIdentity(networkServer: "nas.local", share: "InnerShare")!
private let localUUID = "A1B2C3D4-E5F6-4789-9ABC-DEF012345678"
private let localIdentity = VolumeIdentity(localUUID: localUUID)!
private let bootUUID = "00000000-0000-4000-8000-000000000001"
private let bootIdentity = VolumeIdentity(localUUID: bootUUID)!

private func mountedFixture() -> [SystemVolumeMountResolver.MountedVolumeInfo] {
    [
        .init(
            path: "/",
            remountURL: nil,
            uuid: bootUUID
        ),
        .init(
            path: "/Volumes/Photos",
            remountURL: URL(string: "smb://someone@nas.local/Photos"),
            uuid: nil
        ),
        .init(
            path: "/Volumes/Photos/Inner",
            remountURL: URL(string: "smb://nas.local/InnerShare"),
            uuid: nil
        ),
        .init(
            path: "/Volumes/Local",
            remountURL: nil,
            uuid: localUUID
        ),
        .init(
            path: "/Volumes/AFP",
            remountURL: URL(string: "afp://nas.local/AFP"),
            uuid: nil
        ),
    ]
}

private struct LocationCase {
    let path: String
    let expected: Result<FolderLocation, FolderLocationError>
}

private func locationCases() throws -> [LocationCase] {
    [
        LocationCase(
            path: "/Volumes/Photos/2024/Summer Trip",
            expected: .success(FolderLocation(
                volumeIdentity: networkIdentity,
                relativePath: try RelativePath("2024/Summer Trip")
            ))
        ),
        LocationCase(
            path: "/Volumes/Photos/2024/",
            expected: .success(FolderLocation(
                volumeIdentity: networkIdentity,
                relativePath: try RelativePath("2024")
            ))
        ),
        LocationCase(
            path: "/Volumes/Local/Photos/2024",
            expected: .success(FolderLocation(
                volumeIdentity: localIdentity,
                relativePath: try RelativePath("Photos/2024")
            ))
        ),
        LocationCase(
            path: "/Users/example/Library/Application Support",
            expected: .success(FolderLocation(
                volumeIdentity: bootIdentity,
                relativePath: try RelativePath("Users/example/Library/Application Support")
            ))
        ),
        LocationCase(
            path: "/Volumes/Photos/Inner/Sub",
            expected: .success(FolderLocation(
                volumeIdentity: innerIdentity,
                relativePath: try RelativePath("Sub")
            ))
        ),
        LocationCase(
            path: "/private/tmp/existing/sub",
            expected: .success(FolderLocation(
                volumeIdentity: bootIdentity,
                relativePath: try RelativePath("private/tmp/existing/sub")
            ))
        ),
        LocationCase(
            path: "/volumes/photos/2024",
            expected: .success(FolderLocation(
                volumeIdentity: networkIdentity,
                relativePath: try RelativePath("2024")
            ))
        ),
        LocationCase(
            path: "/Volumes/Photos Backup/Album",
            expected: .success(FolderLocation(
                volumeIdentity: bootIdentity,
                relativePath: try RelativePath("Volumes/Photos Backup/Album")
            ))
        ),
        LocationCase(
            path: "/Volumes/Photos/Caf\u{00E9}",
            expected: .success(FolderLocation(
                volumeIdentity: networkIdentity,
                relativePath: try RelativePath("Caf\u{00E9}")
            ))
        ),
        LocationCase(path: "/Volumes/Photos", expected: .failure(.volumeRootSelected)),
        LocationCase(path: "/Volumes/Photos/", expected: .failure(.volumeRootSelected)),
        LocationCase(path: "/Volumes/Photos/Inner", expected: .failure(.volumeRootSelected)),
        LocationCase(path: "/Volumes/AFP", expected: .failure(.unsupportedVolume)),
        LocationCase(path: "/Volumes/AFP/Folder", expected: .failure(.unsupportedVolume)),
        LocationCase(path: "/Volumes/Photos/a/./b", expected: .failure(.invalidFolderPath)),
        LocationCase(path: "/Volumes/Photos/a/../b", expected: .failure(.invalidFolderPath)),
        LocationCase(path: "/Volumes/Photos/a\u{0}b", expected: .failure(.invalidFolderPath)),
        LocationCase(path: "Volumes/Photos/2024", expected: .failure(.invalidFolderPath)),
        LocationCase(path: "", expected: .failure(.invalidFolderPath)),
    ]
}

@Test func folderLocationPreservesDisplaySpellingWithoutURLNormalization() throws {
    let real = SystemFolderLocationResolver(mountedVolumes: { mountedFixture() })
    let nfc = try real.location(forFolderAtPath: "/Volumes/Photos/Caf\u{00E9}")
    let expectedNFC = try RelativePath("Caf\u{00E9}")
    #expect(nfc.relativePath.hasSameDisplaySpelling(as: expectedNFC))

    let privatePath = try real.location(forFolderAtPath: "/private/tmp/existing/sub")
    #expect(privatePath.relativePath.displayPath == "private/tmp/existing/sub")
}

@Test func folderLocationSplitsAndComparesPathsLikeTheCatalog() throws {
    let real = SystemFolderLocationResolver(mountedVolumes: { mountedFixture() })
    // As a `Character`, a slash and the accent after it are one, but not the separator.
    let accent = try real.location(forFolderAtPath: "/Volumes//Photos/\u{0301}album//2024/")
    #expect(accent.volumeIdentity == networkIdentity)
    #expect(accent.relativePath.hasSameDisplaySpelling(as: try RelativePath("\u{0301}album/2024")))

    let mount = SystemVolumeMountResolver.MountedVolumeInfo(path: "/Volumes/Straße", remountURL: nil, uuid: localUUID)
    let folded = try SystemFolderLocationResolver(mountedVolumes: { [mount] })
        .location(forFolderAtPath: "/Volumes/STRASSE/2024")
    #expect(folded == FolderLocation(volumeIdentity: localIdentity, relativePath: try RelativePath("2024")))
}

private struct FakeFolderLocationResolver: FolderLocationResolver {
    let outcomes: [String: Result<FolderLocation, FolderLocationError>]

    func location(forFolderAtPath path: String) throws -> FolderLocation {
        guard let outcome = outcomes[path] else {
            throw FolderLocationError.volumeNotMounted
        }
        return try outcome.get()
    }
}

private func assertFolderLocationContract(_ resolver: any FolderLocationResolver) throws {
    for testCase in try locationCases() {
        switch testCase.expected {
        case .success(let expected):
            #expect(try resolver.location(forFolderAtPath: testCase.path) == expected)
        case .failure(let expected):
            #expect(throws: expected) {
                _ = try resolver.location(forFolderAtPath: testCase.path)
            }
        }
    }
}

@Test func folderLocationContractMatchesFakeAndSystemAdapter() throws {
    let cases = try locationCases()
    let fake = FakeFolderLocationResolver(
        outcomes: Dictionary(uniqueKeysWithValues: cases.map { ($0.path, $0.expected) })
    )
    try assertFolderLocationContract(fake)
    let real = SystemFolderLocationResolver(mountedVolumes: { mountedFixture() })
    try assertFolderLocationContract(real)
}

@Test func folderLocationReportsVolumeNotMountedWhenNoMountContainsPath() throws {
    let mounts = [
        SystemVolumeMountResolver.MountedVolumeInfo(
            path: "/Volumes/Photos",
            remountURL: URL(string: "smb://nas.local/Photos"),
            uuid: nil
        ),
    ]
    let real = SystemFolderLocationResolver(mountedVolumes: { mounts })
    #expect(throws: FolderLocationError.volumeNotMounted) {
        _ = try real.location(forFolderAtPath: "/nowhere/Library")
    }
    let fake = FakeFolderLocationResolver(outcomes: [
        "/nowhere/Library": .failure(.volumeNotMounted),
    ])
    #expect(throws: FolderLocationError.volumeNotMounted) {
        _ = try fake.location(forFolderAtPath: "/nowhere/Library")
    }
}
