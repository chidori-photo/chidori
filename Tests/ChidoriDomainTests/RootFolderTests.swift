import Testing
@testable import ChidoriDomain

@Test func rootFolderDisplayNameIsTheLastPathComponent() throws {
    let path = try RelativePath("Photos/2024/Trip")
    let root = RootFolder(id: 1, volumeID: 2, path: path, indexState: .notIndexed)
    #expect(root.displayName == "Trip")
}

@Test func rootFolderDisplayNameHandlesCombiningMarkAfterSeparator() throws {
    let path = try RelativePath("Photos/\u{0301}album")
    let root = RootFolder(id: 1, volumeID: 2, path: path, indexState: .notIndexed)
    #expect(root.displayName == "\u{0301}album")
}

@Test func volumeStoresItsStableIDAndIdentity() throws {
    let identity = try #require(VolumeIdentity(networkServer: "nas.local", share: "photos"))
    let volume = Volume(id: 3, identity: identity)
    #expect(volume.id == 3)
    #expect(volume.identity == identity)
}
