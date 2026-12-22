// Covers features/catalog/catalog-backup.feature.
import Darwin
import Foundation
import Testing
import ChidoriServices
@testable import ChidoriFileSystem

/// A temporary folder that stands for the top of the NAS volume.
private final class BackupVolume {
    let url: URL
    let mount: VolumeMount
    let store: SystemBackupFileStore
    var folder: URL { url.appendingPathComponent("chidori backups", isDirectory: true) }

    init() throws {
        url = FileManager.default.temporaryDirectory
            .appendingPathComponent("chidori-backup-volume-\(UUID().uuidString)", isDirectory: true)
        let mac = url.appendingPathComponent("mac", isDirectory: true)
        try FileManager.default.createDirectory(at: mac, withIntermediateDirectories: true)
        var info = statfs()
        #expect(statfs(url.path, &info) == 0)
        mount = VolumeMount(path: url.path, sessionID: SystemVolumeConnection.sessionID(of: info))
        store = SystemBackupFileStore(temporaryDirectory: mac)
    }

    deinit { try? FileManager.default.removeItem(at: url) }

    /// The same folder, but the NAS that used to be there is gone.
    var staleMount: VolumeMount {
        VolumeMount(path: mount.path, sessionID: mount.sessionID &+ 1)
    }
}

/// How many memory pages of a file the Mac has in its cache.
private func cachedPageCount(ofFileAt url: URL, size: Int) throws -> Int {
    let file = open(url.path, O_RDONLY)
    try #require(file >= 0)
    defer { close(file) }
    let memory = try #require(mmap(nil, size, PROT_READ, MAP_SHARED, file, 0))
    try #require(memory != MAP_FAILED)
    defer { munmap(memory, size) }
    var pages = [CChar](repeating: 0, count: size / Int(getpagesize()) + 1)
    try #require(mincore(memory, size, &pages) == 0)
    return pages.count { $0 & CChar(MINCORE_INCORE) != 0 }
}

@Test func theBackupFolderIsCreatedAtTheTopOfTheVolume() throws {
    let volume = try BackupVolume()

    #expect(try volume.store.openBackupFolder(on: volume.mount).isEmpty)
    try Data("mine".utf8).write(to: volume.folder.appendingPathComponent("notes.txt"))
    try FileManager.default.createDirectory(
        at: volume.folder.appendingPathComponent("a folder"), withIntermediateDirectories: false
    )
    try FileManager.default.createSymbolicLink(
        atPath: volume.folder.appendingPathComponent("a link").path, withDestinationPath: "notes.txt"
    )

    #expect(try volume.store.openBackupFolder(on: volume.mount) == ["notes.txt"])
}

@Test func nothingIsWrittenIntoAFolderWithoutTheNASBehindIt() throws {
    let volume = try BackupVolume()
    #expect(throws: CatalogBackupError.notConnected) {
        _ = try volume.store.openBackupFolder(on: volume.staleMount)
    }
    #expect(!FileManager.default.fileExists(atPath: volume.folder.path))

    _ = try volume.store.openBackupFolder(on: volume.mount)
    #expect(throws: CatalogBackupError.notConnected) {
        try volume.store.write(Data("a".utf8), to: "a", at: 0, on: volume.staleMount)
    }
    #expect(try volume.store.openBackupFolder(on: volume.mount).isEmpty)

    let nowhere = VolumeMount(path: volume.url.path + "/gone", sessionID: volume.mount.sessionID)
    #expect(throws: CatalogBackupError.notConnected) {
        _ = try volume.store.openBackupFolder(on: nowhere)
    }
}

@Test func aFileIsWrittenAndReadInParts() throws {
    let volume = try BackupVolume()
    _ = try volume.store.openBackupFolder(on: volume.mount)
    let first = Data(repeating: 1, count: 20_000)
    let second = Data(repeating: 2, count: 100)

    try volume.store.write(first, to: "a", at: 0, on: volume.mount)
    try volume.store.write(second, to: "a", at: 20_000, on: volume.mount)

    #expect(try volume.store.read("a", from: 0, count: 20_000, on: volume.mount) == first)
    #expect(try volume.store.read("a", from: 20_000, count: 20_000, on: volume.mount) == second)
    #expect(try volume.store.read("a", from: 20_100, count: 20_000, on: volume.mount).isEmpty)
    // A new file never continues or replaces an existing one.
    #expect(throws: CatalogBackupError.self) {
        try volume.store.write(second, to: "a", at: 0, on: volume.mount)
    }
    #expect(throws: CatalogBackupError.self) {
        try volume.store.write(second, to: "b", at: 100, on: volume.mount)
    }
    #expect(try volume.store.read("a", from: 0, count: 20_000, on: volume.mount) == first)
}

/// The cache could say that a file arrived although the NAS never stored it.
@Test func readingBackDoesNotUseTheMacsCache() throws {
    let volume = try BackupVolume()
    _ = try volume.store.openBackupFolder(on: volume.mount)
    let size = 64 * Int(getpagesize())
    let url = volume.folder.appendingPathComponent("a")
    try Data(repeating: 7, count: size).write(to: url)
    #expect(try cachedPageCount(ofFileAt: url, size: size) > 0)

    let data = try volume.store.read("a", from: 0, count: size, on: volume.mount)

    #expect(data == Data(repeating: 7, count: size))
    #expect(try cachedPageCount(ofFileAt: url, size: size) == 0)
}

@Test func renamingNeverReplacesAnything() throws {
    let volume = try BackupVolume()
    _ = try volume.store.openBackupFolder(on: volume.mount)
    try volume.store.write(Data("new".utf8), to: "new", at: 0, on: volume.mount)
    try volume.store.write(Data("old".utf8), to: "old", at: 0, on: volume.mount)

    #expect(throws: CatalogBackupError.nasFailed) {
        try volume.store.rename("new", to: "old", on: volume.mount)
    }
    #expect(try Data(contentsOf: volume.folder.appendingPathComponent("old")) == Data("old".utf8))

    try volume.store.rename("new", to: "newer", on: volume.mount)
    #expect(try Set(volume.store.openBackupFolder(on: volume.mount)) == ["old", "newer"])
}

@Test func removingNeverRemovesAFolder() throws {
    let volume = try BackupVolume()
    _ = try volume.store.openBackupFolder(on: volume.mount)
    let folder = volume.folder.appendingPathComponent("a", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)

    #expect(throws: CatalogBackupError.self) { try volume.store.remove("a", on: volume.mount) }
    #expect(FileManager.default.fileExists(atPath: folder.path))
}

@Test func aBackupFolderWithoutPermissionSaysSo() throws {
    let volume = try BackupVolume()
    _ = try volume.store.openBackupFolder(on: volume.mount)
    chmod(volume.folder.path, 0o500)
    defer { chmod(volume.folder.path, 0o700) }

    #expect(throws: CatalogBackupError.noPermission) {
        try volume.store.write(Data("a".utf8), to: "a", at: 0, on: volume.mount)
    }
}

/// A symlink could lead into the library.
@Test func aSymlinkInPlaceOfTheBackupFolderIsRefused() throws {
    let volume = try BackupVolume()
    let library = volume.url.appendingPathComponent("library", isDirectory: true)
    try FileManager.default.createDirectory(at: library, withIntermediateDirectories: false)
    try FileManager.default.createSymbolicLink(at: volume.folder, withDestinationURL: library)

    #expect(throws: CatalogBackupError.nasFailed) {
        _ = try volume.store.openBackupFolder(on: volume.mount)
    }
}

@Test(arguments: [
    (ENOSPC, CatalogBackupError.nasFull), (EDQUOT, .nasFull),
    (ENOTCONN, .notConnected), (ETIMEDOUT, .notConnected),
    (EACCES, .noPermission), (EROFS, .noPermission), (EIO, .nasFailed),
])
func errorsOfTheNASGetAReason(code: Int32, reason: CatalogBackupError) {
    #expect(SystemBackupFileStore.error(code) == reason)
}

@Test func onlyTemporaryFoldersOfAnEarlierBackupAreRemovedOnTheMac() throws {
    let volume = try BackupVolume()
    let mine = volume.url.appendingPathComponent("mac/mine", isDirectory: true)
    try FileManager.default.createDirectory(at: mine, withIntermediateDirectories: false)

    let earlier = try volume.store.makeTemporaryFolder()
    let current = try volume.store.makeTemporaryFolder()

    #expect(!FileManager.default.fileExists(atPath: earlier))
    #expect(FileManager.default.fileExists(atPath: current))
    #expect(FileManager.default.fileExists(atPath: mine.path))
    try volume.store.removeTemporaryFolder(atPath: current)
    #expect(!FileManager.default.fileExists(atPath: current))
}
