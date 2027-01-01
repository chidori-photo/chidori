// Covers which errors mean a disconnect in features/indexing/nas-outages.feature.
import Foundation
import Testing
import ChidoriServices
@testable import ChidoriFileSystem

/// Seen only during outages of the NAS (decision 0016).
@Test(arguments: [ENOTCONN, ETIMEDOUT])
func lostConnectionIsAlwaysADisconnect(code: Int32) {
    let posix = NSError(domain: NSPOSIXErrorDomain, code: Int(code))
    let wrapped = NSError(
        domain: NSCocoaErrorDomain,
        code: NSFileReadUnknownError,
        userInfo: [NSUnderlyingErrorKey: posix]
    )
    #expect(LocalFileSystem.mapError(posix) == .unavailable)
    #expect(LocalFileSystem.mapError(wrapped) == .unavailable)
    #expect(FileContentHasher.mapErrno(code) == .unavailable)
}

/// These can also mean a damaged disk or one bad folder, so the connection
/// check has to judge them.
@Test(arguments: [EIO, ESTALE, ENXIO, ENODEV, EHOSTUNREACH, ENETUNREACH, EHOSTDOWN, ENETDOWN, ECONNRESET])
func otherErrorsAreNotADisconnectByThemselves(code: Int32) {
    let posix = NSError(domain: NSPOSIXErrorDomain, code: Int(code))
    #expect(LocalFileSystem.mapError(posix) == .ioFailure(code))
    #expect(FileContentHasher.mapErrno(code) == .ioFailure(code))
}

@Test func errorMappingDistinguishesNotFoundPermissionNotDirectoryAndIO() {
    #expect(
        LocalFileSystem.mapError(NSError(domain: NSPOSIXErrorDomain, code: Int(ENOENT)))
            == FileSystemError.notFound
    )
    #expect(
        LocalFileSystem.mapError(NSError(domain: NSPOSIXErrorDomain, code: Int(EACCES)))
            == FileSystemError.permissionDenied
    )
    #expect(
        LocalFileSystem.mapError(NSError(domain: NSPOSIXErrorDomain, code: Int(ENOTDIR)))
            == FileSystemError.notDirectory
    )
    #expect(
        LocalFileSystem.mapError(NSError(domain: NSPOSIXErrorDomain, code: Int(ENOSPC)))
            == FileSystemError.ioFailure(Int32(ENOSPC))
    )

    let cocoaUnknown = NSError(
        domain: NSCocoaErrorDomain,
        code: NSFileReadUnknownError,
        userInfo: [
            NSUnderlyingErrorKey: NSError(domain: NSPOSIXErrorDomain, code: Int(EACCES)),
        ]
    )
    #expect(LocalFileSystem.mapError(cocoaUnknown) == FileSystemError.permissionDenied)

    let bareCocoa = NSError(domain: NSCocoaErrorDomain, code: NSFileReadUnknownError)
    #expect(
        LocalFileSystem.mapError(bareCocoa) == FileSystemError.ioFailure(Int32(NSFileReadUnknownError))
    )
}

@Test func aDateThatIsNotFiniteOrDoesNotFitIsNoFileTime() {
    #expect(FileTime.milliseconds(Date(timeIntervalSince1970: .nan)) == nil)
    #expect(FileTime.milliseconds(Date(timeIntervalSince1970: .infinity)) == nil)
    #expect(FileTime.milliseconds(Date(timeIntervalSince1970: 1e30)) == nil)
    #expect(FileTime.milliseconds(Date(timeIntervalSince1970: 1.5)) == 1500)
}

/// As the times that the catalog has already. Rounded down, this one would be in the second before, and its photo
/// would count as changed.
@Test func aFileTimeIsRoundedToTheNearestMillisecond() {
    #expect(FileTime.milliseconds(Date(timeIntervalSince1970: 1.9996)) == 2_000)
    #expect(FileTime.milliseconds(timespec(tv_sec: 1, tv_nsec: 999_600_000)) == 2_000)
}

@Test func localFileSystemMapsPermissionDeniedWhenParentCannotBeTraversed() throws {
    let rootURL = FileManager.default.temporaryDirectory
        .appendingPathComponent("chidori-perm-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: rootURL) }

    let blockedURL = rootURL.appendingPathComponent("blocked", isDirectory: true)
    try FileManager.default.createDirectory(at: blockedURL, withIntermediateDirectories: true)
    try Data("x".utf8).write(to: blockedURL.appendingPathComponent("child.txt"))
    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: blockedURL.path)
    defer {
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: blockedURL.path)
    }

    #expect(throws: FileSystemError.permissionDenied) {
        _ = try LocalFileSystem().listDirectory(atPath: blockedURL.appendingPathComponent("child.txt").path)
    }
    // Being refused doesn't mean that nothing is there.
    #expect(throws: FileSystemError.permissionDenied) {
        _ = try LocalFileSystem().entryKind(atPath: blockedURL.appendingPathComponent("child.txt").path)
    }
}
