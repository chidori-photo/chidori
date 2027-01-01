import Darwin
import Foundation
import Testing
import ChidoriDomain
import ChidoriServices
import TestSupport
@testable import ChidoriFileSystem

private final class OutcomeBox: @unchecked Sendable {
    private let lock = NSLock()
    private var outcomes: [FileRenameOutcome] = []

    func record(_ outcome: FileRenameOutcome) {
        lock.withLock { outcomes.append(outcome) }
    }

    var value: FileRenameOutcome? { lock.withLock { outcomes.first } }
}

private struct WaitTimedOut: Error {}

private func waitUntil(_ condition: @escaping @Sendable () -> Bool) async throws {
    let deadline = ContinuousClock.now + hangLimit
    while !condition() {
        guard ContinuousClock.now < deadline else {
            throw WaitTimedOut()
        }
        await pauseBetweenPolls()
    }
}

private func rename(
    with mover: LocalFileMover, _ request: FileRenameRequest
) async throws -> FileRenameOutcome {
    let box = OutcomeBox()
    mover.rename(request) { box.record($0) }
    let deadline = ContinuousClock.now + hangLimit
    while box.value == nil {
        guard ContinuousClock.now < deadline else {
            throw WaitTimedOut()
        }
        try await Task.sleep(for: .milliseconds(2))
    }
    return try #require(box.value)
}

/// The NAS can have renamed the file just before the connection was lost.
@Test(arguments: [ENOTCONN, ETIMEDOUT, EIO, ESTALE, EHOSTDOWN])
func aLostConnectionLeavesOpenWhetherTheFileWasRenamed(code: Int32) {
    guard case .unclear = LocalFileMover.outcome(ofFailedRename: code) else {
        Issue.record("\(code) doesn't say that nothing was renamed")
        return
    }
}

@Test(arguments: [ENOENT, EEXIST, ENOTDIR, ELOOP, EACCES, EPERM, EXDEV, ENOTSUP, EINVAL, ENAMETOOLONG, EROFS])
func aRefusedRenameChangedNothing(code: Int32) {
    guard case .failed = LocalFileMover.outcome(ofFailedRename: code) else {
        Issue.record("\(code) refuses the rename")
        return
    }
}

/// A test seam tells the mover that one of the two parent folders belongs to another mounting.
/// Both folders are on the temporary mount, so without the check the rename would succeed.
@Test(arguments: ["Album/Inside", "Other/Deeper"])
func aFileMoverRefusesAFolderOnAnotherMounting(folderName: String) async throws {
    let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("chidori-mover-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let album = folder.appendingPathComponent("Album/Inside", isDirectory: true)
    let other = folder.appendingPathComponent("Other/Deeper", isDirectory: true)
    try FileManager.default.createDirectory(at: album, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
    let source = album.appendingPathComponent("photo.jpg")
    try Data("photo".utf8).write(to: source)

    var info = statfs()
    try #require(statfs(folder.path, &info) == 0)
    let mount = VolumeMount(path: folder.path, sessionID: SystemVolumeConnection.sessionID(of: info))
    let watched = URL(fileURLWithPath: folder.path + "/" + folderName)
    let resolved = try #require(realpath(watched.path, nil))
    defer { free(resolved) }
    let watchedPath = String(cString: resolved)
    let mover = LocalFileMover { descriptor in
        let actual = try session(ofDescriptor: descriptor)
        return path(ofDescriptor: descriptor) == watchedPath ? actual &+ 1 : actual
    }
    let request = FileRenameRequest(
        from: MountedPath(mount: mount, path: try RelativePath("Album/Inside/photo.jpg")),
        to: MountedPath(mount: mount, path: try RelativePath("Other/Deeper/renamed.jpg")))

    let outcome = try await rename(with: mover, request)
    #expect(outcome == .failed(.differentVolume))
    #expect(FileManager.default.fileExists(atPath: source.path))
    #expect(!FileManager.default.fileExists(atPath: other.appendingPathComponent("renamed.jpg").path))
}

private func path(ofDescriptor descriptor: Int32) -> String {
    var path = [UInt8](repeating: 0, count: Int(MAXPATHLEN))
    guard fcntl(descriptor, F_GETPATH, &path) == 0 else {
        return ""
    }
    return String(decoding: path.prefix { $0 != 0 }, as: UTF8.self)
}

private struct StatfsFailed: Error {}

private func session(ofDescriptor descriptor: Int32) throws -> UInt64 {
    var info = statfs()
    guard fstatfs(descriptor, &info) == 0 else {
        throw StatfsFailed()
    }
    return SystemVolumeConnection.sessionID(of: info)
}

@Test func aSymbolicLinkDeeperInTheFolderPathIsNotFollowed() async throws {
    let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("chidori-mover-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let real = folder.appendingPathComponent("Real", isDirectory: true)
    try FileManager.default.createDirectory(at: real, withIntermediateDirectories: false)
    let photo = real.appendingPathComponent("photo.jpg")
    try Data("photo".utf8).write(to: photo)
    let album = folder.appendingPathComponent("Album", isDirectory: true)
    try FileManager.default.createDirectory(at: album, withIntermediateDirectories: false)
    try FileManager.default.createSymbolicLink(
        at: album.appendingPathComponent("Link"), withDestinationURL: real)

    var info = statfs()
    try #require(statfs(folder.path, &info) == 0)
    let mount = VolumeMount(path: folder.path, sessionID: SystemVolumeConnection.sessionID(of: info))
    let request = FileRenameRequest(
        from: MountedPath(mount: mount, path: try RelativePath("Album/Link/photo.jpg")),
        to: MountedPath(mount: mount, path: try RelativePath("Real/moved.jpg")))

    let outcome = try await rename(with: LocalFileMover(), request)
    #expect(outcome == .failed(.notDirectory))
    #expect(FileManager.default.fileExists(atPath: photo.path))
    #expect(!FileManager.default.fileExists(atPath: real.appendingPathComponent("moved.jpg").path))
}

@Test func aSymbolicLinkInTheDestinationFolderPathIsNotFollowed() async throws {
    let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("chidori-mover-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let real = folder.appendingPathComponent("Real", isDirectory: true)
    try FileManager.default.createDirectory(at: real, withIntermediateDirectories: false)
    let photo = real.appendingPathComponent("photo.jpg")
    try Data("photo".utf8).write(to: photo)
    try FileManager.default.createSymbolicLink(
        at: folder.appendingPathComponent("Link"), withDestinationURL: real)

    var info = statfs()
    try #require(statfs(folder.path, &info) == 0)
    let mount = VolumeMount(path: folder.path, sessionID: SystemVolumeConnection.sessionID(of: info))
    let request = FileRenameRequest(
        from: MountedPath(mount: mount, path: try RelativePath("Real/photo.jpg")),
        to: MountedPath(mount: mount, path: try RelativePath("Link/moved.jpg")))

    let outcome = try await rename(with: LocalFileMover(), request)
    #expect(outcome == .failed(.notDirectory))
    #expect(FileManager.default.fileExists(atPath: photo.path))
    #expect(!FileManager.default.fileExists(atPath: real.appendingPathComponent("moved.jpg").path))
}

@Test func aFileMoverNeverReplacesASymbolicLinkAndRenamesOneAsALink() async throws {
    let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("chidori-mover-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let album = folder.appendingPathComponent("Album", isDirectory: true)
    try FileManager.default.createDirectory(at: album, withIntermediateDirectories: false)
    let target = album.appendingPathComponent("target.txt")
    let photo = album.appendingPathComponent("photo.jpg")
    try Data("target".utf8).write(to: target)
    try Data("photo".utf8).write(to: photo)
    let link = album.appendingPathComponent("link")
    let dangling = album.appendingPathComponent("dangling")
    let sourceLink = album.appendingPathComponent("sourceLink")
    try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: "target.txt")
    try FileManager.default.createSymbolicLink(atPath: dangling.path, withDestinationPath: "nowhere")
    try FileManager.default.createSymbolicLink(atPath: sourceLink.path, withDestinationPath: "target.txt")

    var info = statfs()
    try #require(statfs(folder.path, &info) == 0)
    let mount = VolumeMount(path: folder.path, sessionID: SystemVolumeConnection.sessionID(of: info))
    let mover = LocalFileMover()

    let overLink = try await rename(
        with: mover,
        FileRenameRequest(
            from: MountedPath(mount: mount, path: try RelativePath("Album/photo.jpg")),
            to: MountedPath(mount: mount, path: try RelativePath("Album/link"))))
    #expect(overLink == .failed(.alreadyExists))
    #expect(try String(contentsOf: target, encoding: .utf8) == "target")
    #expect(try String(contentsOf: photo, encoding: .utf8) == "photo")

    let overDangling = try await rename(
        with: mover,
        FileRenameRequest(
            from: MountedPath(mount: mount, path: try RelativePath("Album/photo.jpg")),
            to: MountedPath(mount: mount, path: try RelativePath("Album/dangling"))))
    #expect(overDangling == .failed(.alreadyExists))
    #expect(try FileManager.default.destinationOfSymbolicLink(atPath: dangling.path) == "nowhere")
    #expect(try String(contentsOf: photo, encoding: .utf8) == "photo")

    let renameLink = try await rename(
        with: mover,
        FileRenameRequest(
            from: MountedPath(mount: mount, path: try RelativePath("Album/sourceLink")),
            to: MountedPath(mount: mount, path: try RelativePath("Album/movedLink"))))
    #expect(renameLink == .renamed)
    #expect(try FileManager.default.destinationOfSymbolicLink(atPath: album.appendingPathComponent("movedLink").path) == "target.txt")
    #expect(try String(contentsOf: target, encoding: .utf8) == "target")
    #expect(!FileManager.default.fileExists(atPath: sourceLink.path))
}

@Test func aHungLocalFileMoverReportsLaterOnAnotherThread() async throws {
    let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("chidori-mover-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let source = folder.appendingPathComponent("photo.jpg")
    try Data("photo".utf8).write(to: source)

    var info = statfs()
    try #require(statfs(folder.path, &info) == 0)
    let mount = VolumeMount(path: folder.path, sessionID: SystemVolumeConnection.sessionID(of: info))
    let gate = RenameGate()
    defer { gate.open() }
    let mover = LocalFileMover { request in
        gate.block()
        return LocalFileMover.perform(request)
    }
    let box = ThreadedOutcomeBox()
    let callerThread = UInt(bitPattern: UnsafeRawPointer(pthread_self()))
    mover.rename(FileRenameRequest(
        from: MountedPath(mount: mount, path: try RelativePath("photo.jpg")),
        to: MountedPath(mount: mount, path: try RelativePath("renamed.jpg"))
    )) { outcome in
        box.record(outcome, thread: UInt(bitPattern: UnsafeRawPointer(pthread_self())))
    }
    try await waitUntil { gate.hasBlocked }
    #expect(box.count == 0, "the caller has no answer while the rename hangs")

    gate.open()
    try await waitUntil { box.count == 1 }
    let answer = try #require(box.answer)
    #expect(answer.outcome == .renamed)
    #expect(answer.thread != callerThread)
    #expect(try String(contentsOf: folder.appendingPathComponent("renamed.jpg"), encoding: .utf8) == "photo")
    #expect(!FileManager.default.fileExists(atPath: source.path))
}

private final class RenameGate: @unchecked Sendable {
    private let condition = NSCondition()
    private var blocked = false
    private var opened = false

    func block() {
        condition.lock()
        blocked = true
        condition.broadcast()
        let end = hangDeadline()
        while !opened, condition.wait(until: end) {}
        condition.unlock()
    }

    var hasBlocked: Bool {
        condition.withLock { blocked }
    }

    func open() {
        condition.withLock {
            self.opened = true
            condition.broadcast()
        }
    }
}

private struct ThreadedOutcome: Sendable {
    let outcome: FileRenameOutcome
    let thread: UInt
}

private final class ThreadedOutcomeBox: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [ThreadedOutcome] = []

    func record(_ outcome: FileRenameOutcome, thread: UInt) {
        lock.withLock { values.append(ThreadedOutcome(outcome: outcome, thread: thread)) }
    }

    var count: Int { lock.withLock { values.count } }
    var answer: ThreadedOutcome? { lock.withLock { values.first } }
}

@Test func aSymbolicLinkInTheFolderPathIsNotFollowed() async throws {
    let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("chidori-mover-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let real = folder.appendingPathComponent("Real", isDirectory: true)
    try FileManager.default.createDirectory(at: real, withIntermediateDirectories: false)
    let photo = real.appendingPathComponent("photo.jpg")
    try Data("photo".utf8).write(to: photo)
    try FileManager.default.createSymbolicLink(
        at: folder.appendingPathComponent("Link"), withDestinationURL: real)

    var info = statfs()
    try #require(statfs(folder.path, &info) == 0)
    let mount = VolumeMount(path: folder.path, sessionID: SystemVolumeConnection.sessionID(of: info))
    let request = FileRenameRequest(
        from: MountedPath(mount: mount, path: try RelativePath("Link/photo.jpg")),
        to: MountedPath(mount: mount, path: try RelativePath("Real/moved.jpg")))

    let outcome = try await rename(with: LocalFileMover(), request)
    #expect(outcome == .failed(.notDirectory))
    #expect(FileManager.default.fileExists(atPath: photo.path))
    #expect(!FileManager.default.fileExists(atPath: real.appendingPathComponent("moved.jpg").path))
}
