import Foundation
import Testing
import ChidoriServices
@testable import ChidoriFileSystem

@Test func errorMappingDistinguishesNotFoundPermissionNotDirectoryUnavailableAndIO() {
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
        LocalFileSystem.mapError(NSError(domain: NSPOSIXErrorDomain, code: Int(EIO)))
            == FileSystemError.unavailable
    )
    #expect(
        LocalFileSystem.mapError(NSError(domain: NSPOSIXErrorDomain, code: Int(ESTALE)))
            == FileSystemError.unavailable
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

@Test func epochMillisecondsRejectsNonFiniteAndOutOfRangeDates() {
    #expect(LocalFileSystem.epochMilliseconds(from: Date(timeIntervalSince1970: .nan)) == nil)
    #expect(LocalFileSystem.epochMilliseconds(from: Date(timeIntervalSince1970: .infinity)) == nil)
    #expect(LocalFileSystem.epochMilliseconds(from: Date(timeIntervalSince1970: 1e30)) == nil)
    #expect(LocalFileSystem.epochMilliseconds(from: Date(timeIntervalSince1970: 1.5)) == 1500)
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
}
