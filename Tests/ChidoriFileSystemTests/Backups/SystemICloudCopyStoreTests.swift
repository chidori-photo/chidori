// Covers features/catalog/catalog-backup.feature.
import Foundation
import Testing
import ChidoriServices
@testable import ChidoriFileSystem

/// A temporary folder that stands for iCloud Drive.
private final class Drive {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("chidori-icloud-\(UUID().uuidString)", isDirectory: true)
    var drive: URL { url.appendingPathComponent("drive", isDirectory: true) }
    var folder: URL { drive.appendingPathComponent("Chidori Backups", isDirectory: true) }
    var backup: URL { url.appendingPathComponent("catalog.sqlite") }

    init() throws {
        try FileManager.default.createDirectory(at: drive, withIntermediateDirectories: true)
        try Data("catalog".utf8).write(to: backup)
    }

    func store(isSignedIn: Bool = true) -> SystemICloudCopyStore {
        SystemICloudCopyStore(drive: drive, isSignedIn: { isSignedIn })
    }

    deinit { try? FileManager.default.removeItem(at: url) }
}

@Test func aCopyIsPutIntoAFolderOfItsOwn() throws {
    let drive = try Drive()
    let store = drive.store()
    #expect(try store.files().isEmpty)

    try store.add(fileAtPath: drive.backup.path, as: "a")
    try store.add(fileAtPath: drive.backup.path, as: "b")

    #expect(try Set(store.files().map(\.name)) == ["a", "b"])
    #expect(try Data(contentsOf: drive.folder.appendingPathComponent("a")) == Data("catalog".utf8))
    #expect(FileManager.default.fileExists(atPath: drive.backup.path))
    // macOS doesn't upload what is in a temporary folder.
    #expect(try store.files().allSatisfy { $0.upload == .waiting })

    try store.remove("a")
    #expect(try store.files().map(\.name) == ["b"])
}

@Test func nothingInICloudDriveIsReplaced() throws {
    let drive = try Drive()
    let store = drive.store()
    try store.add(fileAtPath: drive.backup.path, as: "a")
    try Data("newer".utf8).write(to: drive.backup)

    #expect(throws: ICloudCopyError.failed) { try store.add(fileAtPath: drive.backup.path, as: "a") }

    #expect(try Data(contentsOf: drive.folder.appendingPathComponent("a")) == Data("catalog".utf8))
}

@Test func foldersInICloudDriveAreNeitherListedNorRemoved() throws {
    let drive = try Drive()
    let mine = drive.folder.appendingPathComponent("mine", isDirectory: true)
    try FileManager.default.createDirectory(at: mine, withIntermediateDirectories: true)

    #expect(try drive.store().files().isEmpty)
    #expect(throws: ICloudCopyError.self) { try drive.store().remove("mine") }

    #expect(FileManager.default.fileExists(atPath: mine.path))
}

/// The folder can still be there after signing out.
@Test func withoutICloudDriveNothingIsWritten() throws {
    let drive = try Drive()
    let signedOut = drive.store(isSignedIn: false)
    #expect(throws: ICloudCopyError.unavailable) { try signedOut.files() }
    #expect(throws: ICloudCopyError.unavailable) { try signedOut.add(fileAtPath: drive.backup.path, as: "a") }
    #expect(!FileManager.default.fileExists(atPath: drive.folder.path))

    try FileManager.default.removeItem(at: drive.drive)
    #expect(throws: ICloudCopyError.unavailable) {
        try drive.store().add(fileAtPath: drive.backup.path, as: "a")
    }
    #expect(!FileManager.default.fileExists(atPath: drive.drive.path))
}

@Test func aFolderThatICannotWriteToIsReported() throws {
    let drive = try Drive()
    try FileManager.default.createDirectory(at: drive.folder, withIntermediateDirectories: false)
    try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: drive.folder.path)
    defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: drive.folder.path) }

    #expect(throws: ICloudCopyError.noPermission) {
        try drive.store().add(fileAtPath: drive.backup.path, as: "a")
    }
}

@Test func whatMacOSSaysAboutAnUploadIsUnderstood() {
    func upload(_ isUploaded: Bool?, _ code: Int? = nil) -> ICloudUpload {
        SystemICloudCopyStore.upload(
            isUploaded: isUploaded, error: code.map { NSError(domain: NSCocoaErrorDomain, code: $0) }
        )
    }
    #expect(upload(true) == .done)
    #expect(upload(false) == .waiting)
    #expect(upload(nil) == .waiting)
    #expect(upload(false, NSUbiquitousFileNotUploadedDueToQuotaError) == .iCloudFull)
    #expect(upload(false, NSUbiquitousFileUbiquityServerNotAvailable) == .waiting)
    #expect(upload(false, NSFileWriteUnknownError) == .failed)
}
