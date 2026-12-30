// Covers "The Mac still says that the photo is gone" in features/labeling/labels-and-moves.feature, and
// "My backup program has nothing to read again because I used chidori" in
// features/indexing/unchanged-status-time.feature.
import Darwin
import Foundation
import Testing
import ChidoriServices
@testable import ChidoriFileSystem

private struct TemporaryFolder: ~Copyable {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("chidori-opened-\(UUID().uuidString)")

    init() throws { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }

    deinit {
        chmod(url.path, 0o700)
        try? FileManager.default.removeItem(at: url)
    }
}

/// The real calls on the Mac's own disk, except for what macOS says or does otherwise about a NAS.
private struct AlteredCalls: NameCalls {
    /// Whether opening a whole path finds nothing, as while the Mac still says that a folder in it is gone.
    var findsNoPaths = false
    /// Runs before a name is looked up that wasn't there when it was opened.
    var beforeLookingUp: () throws -> Void = {}
    private let system = SystemNameCalls()

    func open(_ name: String, in folder: Int32?) throws -> Int32 {
        if findsNoPaths, folder == nil, !name.hasSuffix(".volume") { throw FileSystemError.notFound }
        return try system.open(name, in: folder)
    }

    func entry(of opened: Int32, name: String) throws -> FileEntry { try system.entry(of: opened, name: name) }

    func lookUp(_ name: String, in folder: Int32?) throws -> FileEntry? {
        try beforeLookingUp()
        return try system.lookUp(name, in: folder)
    }

    func close(_ opened: Int32) { system.close(opened) }
}

/// macOS's SMB client says "not found" for any error while it opens a file that it doesn't know yet, also if
/// the NAS refused to answer. So that alone never means that a photo is gone.
@Test func aRefusedAnswerIsNotTakenForAMissingFile() throws {
    let folder = try TemporaryFolder()
    let path = folder.url.path
    let calls = AlteredCalls(beforeLookingUp: { chmod(path, 0) })
    #expect(throws: FileSystemError.permissionDenied) {
        _ = try calls.openedEntry(atPath: path + "/a.jpg", onVolumeAt: path)
    }
}

/// Either the file has just come, or one of the two answers is old. The next check asks again.
@Test func nobodyKnowsIfOpeningAndLookingUpSayDifferentThings() throws {
    let folder = try TemporaryFolder()
    let file = folder.url.appendingPathComponent("a.jpg")
    let calls = AlteredCalls(beforeLookingUp: { try Data("a".utf8).write(to: file) })
    #expect(throws: FileSystemError.ioFailure(EAGAIN)) {
        _ = try calls.openedEntry(atPath: file.path, onVolumeAt: folder.url.path)
    }
}

/// The names are opened one after the other then. An accent at the start of one belongs to the name, not to
/// the slash before it.
@Test func aPhotoIsFoundWhileTheMacStillSaysThatItsFolderIsGone() throws {
    let folder = try TemporaryFolder()
    let volume = folder.url.appendingPathComponent("a.volume")
    let trip = volume.appendingPathComponent("Trips/\u{301}Rome")
    try FileManager.default.createDirectory(at: trip, withIntermediateDirectories: true)
    let file = trip.appendingPathComponent("a.jpg")
    try Data("abc".utf8).write(to: file)
    let calls = AlteredCalls(findsNoPaths: true)
    let found = try calls.openedEntry(atPath: file.path, onVolumeAt: volume.path)
    #expect(try found == LocalFileSystem().entry(atPath: file.path))
    #expect(found?.fileSize == 3)
    for gone in ["Trips/\u{301}Rome/b.jpg", "Trips/Oslo/a.jpg"] {
        #expect(try calls.openedEntry(atPath: volume.path + "/" + gone, onVolumeAt: volume.path) == nil)
    }
}

/// Without its volume, nobody knows whether a photo is gone.
@Test func aPhotoIsNotGoneWithItsVolume() throws {
    let folder = try TemporaryFolder()
    let volume = folder.url.path + "/gone"
    #expect(throws: FileSystemError.notFound) {
        _ = try LocalFileSystem().openedEntry(atPath: volume + "/a.jpg", onVolumeAt: volume)
    }
}

/// The error is about the folder. Only a symlink in the place itself counts as something else than a photo.
@Test func aFolderThatIsALinkToItselfIsNotTakenForAMissingFile() throws {
    let folder = try TemporaryFolder()
    let loop = folder.url.path + "/loop"
    #expect(symlink(loop, loop) == 0)
    #expect(throws: FileSystemError.ioFailure(ELOOP)) {
        _ = try LocalFileSystem().openedEntry(atPath: loop + "/a.jpg", onVolumeAt: folder.url.path)
    }
}

/// Only opening it asks for that, so this shows that the file is opened.
@Test func aFileThatCannotBeOpenedIsNotGone() throws {
    let folder = try TemporaryFolder()
    let file = folder.url.appendingPathComponent("a.jpg")
    try Data("a".utf8).write(to: file)
    #expect(chmod(file.path, 0) == 0)
    #expect(throws: FileSystemError.permissionDenied) {
        _ = try LocalFileSystem().openedEntry(atPath: file.path, onVolumeAt: folder.url.path)
    }
}

@Test func openingAFileChangesNoneOfItsTimesAndLeavesNothingOpen() throws {
    let folder = try TemporaryFolder()
    let file = folder.url.appendingPathComponent("a.jpg")
    try Data("a".utf8).write(to: file)
    func times() -> [Int] {
        var info = stat()
        #expect(lstat(file.path, &info) == 0)
        return [info.st_atimespec, info.st_mtimespec, info.st_ctimespec].flatMap { [$0.tv_sec, $0.tv_nsec] }
    }
    let before = times()
    #expect(try LocalFileSystem().openedEntry(atPath: file.path, onVolumeAt: folder.url.path)?.fileSize == 1)
    #expect(times() == before)
    // This one opens the folder's names one after the other, too.
    let gone = folder.url.path + "/b.jpg"
    #expect(try LocalFileSystem().openedEntry(atPath: gone, onVolumeAt: folder.url.deletingLastPathComponent().path) == nil)
    let name = folder.url.lastPathComponent
    let isStillOpen = (0..<getdtablesize()).contains { descriptor in
        var path = [UInt8](repeating: 0, count: Int(MAXPATHLEN))
        return fcntl(descriptor, F_GETPATH, &path) == 0 && String(decoding: path, as: UTF8.self).contains(name)
    }
    #expect(!isStillOpen)
}
