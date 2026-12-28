// Covers features/catalog/catalog-backup.feature.
import Darwin
import Foundation
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriFileSystem

/// A temporary folder that stands for the top of the NAS volume, with a backup
/// folder a few levels down.
private final class BackupVolume {
    let url: URL
    let mount: VolumeMount
    let backups: MountedBackupFolder
    let store: SystemBackupFileStore
    var folder: URL { url.appendingPathComponent("some/nested/folder", isDirectory: true) }

    init() throws {
        url = FileManager.default.temporaryDirectory
            .appendingPathComponent("chidori-backup-volume-\(UUID().uuidString)", isDirectory: true)
        let mac = url.appendingPathComponent("mac", isDirectory: true)
        try FileManager.default.createDirectory(at: mac, withIntermediateDirectories: true)
        var info = statfs()
        #expect(statfs(url.path, &info) == 0)
        mount = VolumeMount(path: url.path, sessionID: SystemVolumeConnection.sessionID(of: info))
        backups = MountedBackupFolder(mount: mount, path: try RelativePath("some/nested/folder"))
        store = SystemBackupFileStore(temporaryDirectory: mac)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: url) }

    /// The same folder, but the NAS that used to be there is gone.
    var staleBackups: MountedBackupFolder {
        MountedBackupFolder(
            mount: VolumeMount(path: mount.path, sessionID: mount.sessionID &+ 1), path: backups.path
        )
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

@Test func onlyFilesInTheBackupFolderAreListed() throws {
    let volume = try BackupVolume()

    #expect(try volume.store.fileNames(in: volume.backups).isEmpty)
    try Data("mine".utf8).write(to: volume.folder.appendingPathComponent("notes.txt"))
    try FileManager.default.createDirectory(
        at: volume.folder.appendingPathComponent("a folder"), withIntermediateDirectories: false
    )
    try FileManager.default.createSymbolicLink(
        atPath: volume.folder.appendingPathComponent("a link").path, withDestinationPath: "notes.txt"
    )

    #expect(try volume.store.fileNames(in: volume.backups) == ["notes.txt"])
}

@Test func nothingIsWrittenIntoAFolderWithoutTheNASBehindIt() throws {
    let volume = try BackupVolume()

    #expect(throws: CatalogBackupError.notConnected) {
        _ = try volume.store.fileNames(in: volume.staleBackups)
    }
    #expect(throws: CatalogBackupError.notConnected) {
        try volume.store.write(Data("a".utf8), to: "a", at: 0, in: volume.staleBackups)
    }
    #expect(try volume.store.fileNames(in: volume.backups).isEmpty)

    let nowhere = MountedBackupFolder(
        mount: VolumeMount(path: volume.url.path + "/gone", sessionID: volume.mount.sessionID),
        path: volume.backups.path
    )
    #expect(throws: CatalogBackupError.notConnected) {
        _ = try volume.store.fileNames(in: nowhere)
    }
}

@Test func aMissingBackupFolderIsReportedAndNeverCreated() throws {
    let volume = try BackupVolume()
    let renamed = volume.url.appendingPathComponent("some/other")
    try FileManager.default.moveItem(at: volume.folder.deletingLastPathComponent(), to: renamed)

    #expect(throws: CatalogBackupError.folderMissing) {
        _ = try volume.store.fileNames(in: volume.backups)
    }
    #expect(throws: CatalogBackupError.folderMissing) {
        try volume.store.write(Data("a".utf8), to: "a", at: 0, in: volume.backups)
    }
    #expect(try FileManager.default.contentsOfDirectory(
        atPath: volume.url.appendingPathComponent("some").path) == ["other"])

    // A file in its place isn't the folder either.
    try Data().write(to: volume.url.appendingPathComponent("some/nested"))
    #expect(throws: CatalogBackupError.folderMissing) {
        _ = try volume.store.fileNames(in: volume.backups)
    }
}

/// `/dev` is a volume of its own on every Mac. This only lists its files.
@Test func aFolderOnAVolumeInsideThisOneIsNotTheBackupFolder() throws {
    var info = statfs()
    try #require(statfs("/", &info) == 0)
    let root = VolumeMount(path: "/", sessionID: SystemVolumeConnection.sessionID(of: info))

    #expect(throws: CatalogBackupError.folderMissing) {
        _ = try SystemBackupFileStore().fileNames(
            in: MountedBackupFolder(mount: root, path: RelativePath("dev"))
        )
    }
}

@Test func aFileIsWrittenAndReadInParts() throws {
    let volume = try BackupVolume()
    let first = Data(repeating: 1, count: 20_000)
    let second = Data(repeating: 2, count: 100)

    try volume.store.write(first, to: "a", at: 0, in: volume.backups)
    try volume.store.write(second, to: "a", at: 20_000, in: volume.backups)

    #expect(try volume.store.read("a", from: 0, count: 20_000, in: volume.backups) == first)
    #expect(try volume.store.read("a", from: 20_000, count: 20_000, in: volume.backups) == second)
    #expect(try volume.store.read("a", from: 20_100, count: 20_000, in: volume.backups).isEmpty)
    // A new file never continues or replaces an existing one.
    #expect(throws: CatalogBackupError.self) {
        try volume.store.write(second, to: "a", at: 0, in: volume.backups)
    }
    #expect(throws: CatalogBackupError.self) {
        try volume.store.write(second, to: "b", at: 100, in: volume.backups)
    }
    #expect(try volume.store.read("a", from: 0, count: 20_000, in: volume.backups) == first)
}

/// The cache could say that a file arrived although the NAS never stored it.
@Test func readingBackDoesNotUseTheMacsCache() throws {
    let volume = try BackupVolume()
    let size = 64 * Int(getpagesize())
    let url = volume.folder.appendingPathComponent("a")
    try Data(repeating: 7, count: size).write(to: url)
    #expect(try cachedPageCount(ofFileAt: url, size: size) > 0)

    let data = try volume.store.read("a", from: 0, count: size, in: volume.backups)

    #expect(data == Data(repeating: 7, count: size))
    #expect(try cachedPageCount(ofFileAt: url, size: size) == 0)
}

@Test func renamingNeverReplacesAnything() throws {
    let volume = try BackupVolume()
    try volume.store.write(Data("new".utf8), to: "new", at: 0, in: volume.backups)
    try volume.store.write(Data("old".utf8), to: "old", at: 0, in: volume.backups)

    #expect(throws: CatalogBackupError.nasFailed) {
        try volume.store.rename("new", to: "old", in: volume.backups)
    }
    #expect(try Data(contentsOf: volume.folder.appendingPathComponent("old")) == Data("old".utf8))

    try volume.store.rename("new", to: "newer", in: volume.backups)
    #expect(try Set(volume.store.fileNames(in: volume.backups)) == ["old", "newer"])
}

@Test func removingNeverRemovesAFolder() throws {
    let volume = try BackupVolume()
    let folder = volume.folder.appendingPathComponent("a", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)

    #expect(throws: CatalogBackupError.self) { try volume.store.remove("a", in: volume.backups) }
    #expect(FileManager.default.fileExists(atPath: folder.path))
}

@Test func aBackupFolderWithoutPermissionSaysSo() throws {
    let volume = try BackupVolume()
    chmod(volume.folder.path, 0o500)
    defer { chmod(volume.folder.path, 0o700) }

    #expect(throws: CatalogBackupError.noPermission) {
        try volume.store.write(Data("a".utf8), to: "a", at: 0, in: volume.backups)
    }
}

/// A symlink could lead into the library.
@Test func aSymlinkOnTheWayToTheBackupFolderIsRefused() throws {
    let volume = try BackupVolume()
    let library = volume.url.appendingPathComponent("library", isDirectory: true)
    try FileManager.default.moveItem(at: volume.folder.deletingLastPathComponent(), to: library)
    try FileManager.default.createSymbolicLink(
        at: volume.folder.deletingLastPathComponent(), withDestinationURL: library
    )

    #expect(throws: CatalogBackupError.nasFailed) {
        _ = try volume.store.fileNames(in: volume.backups)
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

@Test func theSizeOfTheTemporaryFileIsKnown() throws {
    let volume = try BackupVolume()
    let file = try volume.store.makeTemporaryFolder() + "/catalog.sqlite"
    #expect(throws: CatalogBackupError.catalogNotCopied) { try volume.store.temporaryFileSize(atPath: file) }
    try Data(count: 12_345).write(to: URL(fileURLWithPath: file))
    #expect(try volume.store.temporaryFileSize(atPath: file) == 12_345)
}
