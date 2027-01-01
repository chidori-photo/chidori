import Darwin
import Foundation
import Testing
import ChidoriDomain
import ChidoriServices
import ChidoriFileSystem

/// Where a rename test puts its files, either in a fake or in a real temporary folder.
private protocol FileMoverContractFixture {
    var mover: any FileMover { get }
    var mount: VolumeMount { get }
    func createFolder(_ path: String) throws
    func createFile(_ path: String, contents: String) throws
    func contents(_ path: String) throws -> String?
    func exists(_ path: String) throws -> Bool
    func tearDown() throws
}

private enum FixtureError: Error {
    case statfsFailed(Int32)
}

/// A real temporary folder as the top of a volume.
private final class LocalFileMoverFixture: FileMoverContractFixture {
    let mover: any FileMover = LocalFileMover()
    let rootURL: URL
    let mount: VolumeMount

    init() throws {
        rootURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("chidori-file-mover-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)
        var info = statfs()
        guard statfs(rootURL.path, &info) == 0 else {
            throw FixtureError.statfsFailed(errno)
        }
        let high = UInt32(bitPattern: info.f_fsid.val.0)
        let low = UInt32(bitPattern: info.f_fsid.val.1)
        mount = VolumeMount(path: rootURL.path, sessionID: UInt64(high) << 32 | UInt64(low))
        try createFolder("Album")
        try createFolder("Album/Inside")
        try createFolder("Other")
        try createFile("Album/photo.jpg", contents: "photo")
        try createFile("Album/existing.jpg", contents: "existing")
        try createFile("Album/Inside/deep.txt", contents: "deep")
        try createFile("Other/existing.jpg", contents: "other")
        try createFile("Root.txt", contents: "root")
    }

    private func url(_ path: String) -> URL {
        rootURL.appendingPathComponent(path)
    }

    func createFolder(_ path: String) throws {
        try FileManager.default.createDirectory(at: url(path), withIntermediateDirectories: false)
    }

    func createFile(_ path: String, contents: String) throws {
        try Data(contents.utf8).write(to: url(path))
    }

    func contents(_ path: String) throws -> String? {
        guard FileManager.default.fileExists(atPath: url(path).path) else {
            return nil
        }
        return try String(contentsOf: url(path), encoding: .utf8)
    }

    func exists(_ path: String) throws -> Bool {
        FileManager.default.fileExists(atPath: url(path).path)
    }

    func tearDown() throws {
        try? FileManager.default.removeItem(at: rootURL)
    }
}

/// A file tree in memory, with the same rules as the real adapter for the names it knows. It
/// compares names by exact spelling and models neither case-insensitive volumes, symbolic links
/// nor nested volumes; the real-folder and seam tests cover those.
private final class FakeFileMover: FileMover, @unchecked Sendable {
    enum Entry: Equatable {
        case file(String)
        case folder
    }

    private struct Volume {
        var sessionID: UInt64
        var entries: [String: Entry] = [:]
    }

    private let lock = NSLock()
    private var volumes: [String: Volume] = [:]

    func addVolume(path: String, sessionID: UInt64) {
        lock.withLock { volumes[path] = Volume(sessionID: sessionID) }
    }

    func addFolder(_ path: String) {
        addEntry(path, .folder)
    }

    func addFile(_ path: String, contents: String) {
        addEntry(path, .file(contents))
    }

    private func addEntry(_ path: String, _ entry: Entry) {
        lock.withLock {
            guard let key = volumes.keys.first, var volume = volumes[key] else {
                return
            }
            volume.entries[path] = entry
            volumes[key] = volume
        }
    }

    func exists(_ path: String) -> Bool {
        lock.withLock { volumes.values.first?.entries[path] != nil }
    }

    func contents(_ path: String) -> String? {
        lock.withLock {
            guard case .file(let contents)? = volumes.values.first?.entries[path] else {
                return nil
            }
            return contents
        }
    }

    func rename(_ request: FileRenameRequest, whenEnded completion: @escaping @Sendable (FileRenameOutcome) -> Void) {
        let thread = Thread {
            completion(self.perform(request))
        }
        thread.name = "chidori.test.fake-file-mover"
        thread.start()
    }

    private func perform(_ request: FileRenameRequest) -> FileRenameOutcome {
        let from = request.from
        let to = request.to
        guard from.mount.path.utf8.elementsEqual(to.mount.path.utf8) else {
            return .failed(.differentVolume)
        }
        guard from.mount.sessionID == to.mount.sessionID else {
            return .failed(.differentMounting)
        }
        return lock.withLock {
            guard var volume = volumes[from.mount.path], volume.sessionID == from.mount.sessionID else {
                return .failed(.differentMounting)
            }
            func parentError(_ path: String) -> FileRenameError? {
                guard !path.isEmpty else {
                    return nil
                }
                guard let entry = volume.entries[path] else {
                    return .notFound
                }
                return entry == .folder ? nil : .notDirectory
            }
            if let error = parentError(Self.parent(of: from.path.displayPath)) {
                return .failed(error)
            }
            if let error = parentError(Self.parent(of: to.path.displayPath)) {
                return .failed(error)
            }
            if from.path.displayPath == to.path.displayPath {
                return .renamed
            }
            guard volume.entries[from.path.displayPath] != nil else {
                return .failed(.notFound)
            }
            guard volume.entries[to.path.displayPath] == nil else {
                return .failed(.alreadyExists)
            }
            if volume.entries[from.path.displayPath] == .folder,
               to.path.displayPath.hasPrefix(from.path.displayPath + "/") {
                return .failed(.ioFailure(EINVAL))
            }
            let prefix = from.path.displayPath + "/"
            let moved = volume.entries.filter { key, _ in
                key == from.path.displayPath || key.hasPrefix(prefix)
            }
            for key in moved.keys {
                volume.entries.removeValue(forKey: key)
            }
            for (key, entry) in moved {
                let suffix = String(key.dropFirst(from.path.displayPath.count))
                volume.entries[to.path.displayPath + suffix] = entry
            }
            volumes[from.mount.path] = volume
            return .renamed
        }
    }

    private static func parent(of path: String) -> String {
        let bytes = Array(path.utf8)
        guard let slash = bytes.lastIndex(of: UInt8(ascii: "/")) else {
            return ""
        }
        return String(decoding: bytes[..<slash], as: UTF8.self)
    }
}

private final class FakeFileMoverFixture: FileMoverContractFixture {
    let mover: any FileMover
    let mount = VolumeMount(path: "/Volumes/Test", sessionID: 41)
    private let fake = FakeFileMover()

    init() throws {
        fake.addVolume(path: mount.path, sessionID: mount.sessionID)
        mover = fake
        try createFolder("Album")
        try createFolder("Album/Inside")
        try createFolder("Other")
        try createFile("Album/photo.jpg", contents: "photo")
        try createFile("Album/existing.jpg", contents: "existing")
        try createFile("Album/Inside/deep.txt", contents: "deep")
        try createFile("Other/existing.jpg", contents: "other")
        try createFile("Root.txt", contents: "root")
    }

    func createFolder(_ path: String) throws {
        fake.addFolder(path)
    }

    func createFile(_ path: String, contents: String) throws {
        fake.addFile(path, contents: contents)
    }

    func contents(_ path: String) throws -> String? {
        fake.contents(path)
    }

    func exists(_ path: String) throws -> Bool {
        fake.exists(path)
    }

    func tearDown() throws {}
}

private struct OutcomeAnswer: Sendable {
    let outcome: FileRenameOutcome
    let thread: UInt
}

private final class OutcomeBox: @unchecked Sendable {
    private let lock = NSLock()
    private var answers: [OutcomeAnswer] = []

    func record(_ outcome: FileRenameOutcome) {
        let thread = UInt(bitPattern: UnsafeRawPointer(pthread_self()))
        lock.withLock { answers.append(OutcomeAnswer(outcome: outcome, thread: thread)) }
    }

    var answer: OutcomeAnswer? { lock.withLock { answers.first } }
    var value: FileRenameOutcome? { answer?.outcome }
    var count: Int { lock.withLock { answers.count } }
}

/// Waits before the rename starts, so the caller can see that it hasn't heard an answer yet.
private final class DelayedFileMover: FileMover, @unchecked Sendable {
    private let base: any FileMover
    private let stall: StalledReads

    init(base: any FileMover, stall: StalledReads) {
        self.base = base
        self.stall = stall
    }

    func rename(_ request: FileRenameRequest, whenEnded completion: @escaping @Sendable (FileRenameOutcome) -> Void) {
        let thread = Thread {
            do {
                try self.stall.block()
            } catch {
                completion(.failed(.ioFailure(EIO)))
                return
            }
            self.base.rename(request, whenEnded: completion)
        }
        thread.name = "chidori.test.delayed-file-mover"
        thread.start()
    }
}

private func fixture(real: Bool) throws -> any FileMoverContractFixture {
    if real {
        return try LocalFileMoverFixture()
    }
    return try FakeFileMoverFixture()
}

private func mounted(_ path: String, on mount: VolumeMount) throws -> MountedPath {
    MountedPath(mount: mount, path: try RelativePath(path))
}

private func rename(
    _ mover: any FileMover, from: MountedPath, to: MountedPath
) async throws -> FileRenameOutcome {
    let box = OutcomeBox()
    let callerThread = UInt(bitPattern: UnsafeRawPointer(pthread_self()))
    mover.rename(FileRenameRequest(from: from, to: to)) { box.record($0) }
    try await waitUntil { box.value != nil }
    let answer = try #require(box.answer)
    #expect(answer.thread != callerThread, "completion must run on another thread")
    return answer.outcome
}

@Test(arguments: [false, true])
func aFileMoverRenamesFilesAndFolders(isReal: Bool) async throws {
    let fixture = try fixture(real: isReal)
    defer { try? fixture.tearDown() }

    let renamed = try await rename(
        fixture.mover,
        from: mounted("Album/photo.jpg", on: fixture.mount),
        to: mounted("Album/renamed.jpg", on: fixture.mount))
    #expect(renamed == .renamed)
    #expect(try fixture.contents("Album/renamed.jpg") == "photo")
    #expect(try fixture.contents("Album/photo.jpg") == nil)

    let moved = try await rename(
        fixture.mover,
        from: mounted("Other/existing.jpg", on: fixture.mount),
        to: mounted("Album/moved.jpg", on: fixture.mount))
    #expect(moved == .renamed)
    #expect(try fixture.contents("Album/moved.jpg") == "other")
    #expect(try fixture.contents("Other/existing.jpg") == nil)

    let folder = try await rename(
        fixture.mover,
        from: mounted("Album/Inside", on: fixture.mount),
        to: mounted("Other/Inside", on: fixture.mount))
    #expect(folder == .renamed)
    #expect(try fixture.contents("Other/Inside/deep.txt") == "deep")
    #expect(try fixture.contents("Album/Inside/deep.txt") == nil)

    let root = try await rename(
        fixture.mover,
        from: mounted("Root.txt", on: fixture.mount),
        to: mounted("Other/Root.txt", on: fixture.mount))
    #expect(root == .renamed)
    #expect(try fixture.contents("Other/Root.txt") == "root")
    #expect(try fixture.contents("Root.txt") == nil)
}

@Test(arguments: [false, true])
func aFileMoverNeverReplacesAnything(isReal: Bool) async throws {
    let fixture = try fixture(real: isReal)
    defer { try? fixture.tearDown() }

    let overFile = try await rename(
        fixture.mover,
        from: mounted("Album/photo.jpg", on: fixture.mount),
        to: mounted("Album/existing.jpg", on: fixture.mount))
    #expect(overFile == .failed(.alreadyExists))
    #expect(try fixture.contents("Album/photo.jpg") == "photo")
    #expect(try fixture.contents("Album/existing.jpg") == "existing")

    let overFolder = try await rename(
        fixture.mover,
        from: mounted("Album/photo.jpg", on: fixture.mount),
        to: mounted("Other", on: fixture.mount))
    #expect(overFolder == .failed(.alreadyExists))
    #expect(try fixture.contents("Album/photo.jpg") == "photo")
    #expect(try fixture.exists("Other"))

    let folderOverFolder = try await rename(
        fixture.mover,
        from: mounted("Other", on: fixture.mount),
        to: mounted("Album/Inside", on: fixture.mount))
    #expect(folderOverFolder == .failed(.alreadyExists))
    #expect(try fixture.contents("Other/existing.jpg") == "other")
    #expect(try fixture.contents("Album/Inside/deep.txt") == "deep")

    let folderOverFile = try await rename(
        fixture.mover,
        from: mounted("Other", on: fixture.mount),
        to: mounted("Album/existing.jpg", on: fixture.mount))
    #expect(folderOverFile == .failed(.alreadyExists))
    #expect(try fixture.contents("Other/existing.jpg") == "other")
    #expect(try fixture.contents("Album/existing.jpg") == "existing")

    let intoDescendant = try await rename(
        fixture.mover,
        from: mounted("Album", on: fixture.mount),
        to: mounted("Album/Inside/New", on: fixture.mount))
    #expect(intoDescendant == .failed(.ioFailure(EINVAL)))
    #expect(try fixture.exists("Album/photo.jpg"))
    #expect(try fixture.exists("Album/Inside/deep.txt"))
    #expect(try fixture.exists("Album/Inside/New") == false)
}

@Test(arguments: [false, true])
func aFileMoverRefusesMissingPlacesAndFilesAsFolders(isReal: Bool) async throws {
    let fixture = try fixture(real: isReal)
    defer { try? fixture.tearDown() }

    let missingSource = try await rename(
        fixture.mover,
        from: mounted("Album/missing.jpg", on: fixture.mount),
        to: mounted("Album/new.jpg", on: fixture.mount))
    #expect(missingSource == .failed(.notFound))
    #expect(try fixture.contents("Album/new.jpg") == nil)

    let missingParent = try await rename(
        fixture.mover,
        from: mounted("Album/photo.jpg", on: fixture.mount),
        to: mounted("Missing/new.jpg", on: fixture.mount))
    #expect(missingParent == .failed(.notFound))
    #expect(try fixture.contents("Album/photo.jpg") == "photo")

    let fileAsParent = try await rename(
        fixture.mover,
        from: mounted("Album/photo.jpg", on: fixture.mount),
        to: mounted("Album/photo.jpg/new.jpg", on: fixture.mount))
    #expect(fileAsParent == .failed(.notDirectory))
    #expect(try fixture.contents("Album/photo.jpg") == "photo")
}

@Test(arguments: [false, true])
func aFileMoverRefusesAnotherVolumeOrMounting(isReal: Bool) async throws {
    let fixture = try fixture(real: isReal)
    defer { try? fixture.tearDown() }

    let otherVolume = VolumeMount(path: fixture.mount.path + "-other", sessionID: fixture.mount.sessionID)
    let differentVolume = try await rename(
        fixture.mover,
        from: mounted("Album/photo.jpg", on: fixture.mount),
        to: mounted("Album/moved.jpg", on: otherVolume))
    #expect(differentVolume == .failed(.differentVolume))
    #expect(try fixture.contents("Album/photo.jpg") == "photo")

    let remounted = VolumeMount(path: fixture.mount.path, sessionID: fixture.mount.sessionID &+ 1)
    let differentMounting = try await rename(
        fixture.mover,
        from: mounted("Album/photo.jpg", on: fixture.mount),
        to: mounted("Album/moved.jpg", on: remounted))
    #expect(differentMounting == .failed(.differentMounting))
    #expect(try fixture.contents("Album/photo.jpg") == "photo")
    #expect(try fixture.contents("Album/moved.jpg") == nil)

    let staleBoth = try await rename(
        fixture.mover,
        from: mounted("Album/photo.jpg", on: remounted),
        to: mounted("Album/moved.jpg", on: remounted))
    #expect(staleBoth == .failed(.differentMounting))
    #expect(try fixture.contents("Album/photo.jpg") == "photo")
    #expect(try fixture.contents("Album/moved.jpg") == nil)

    let gone = VolumeMount(path: fixture.mount.path + "-gone", sessionID: fixture.mount.sessionID)
    let missingMount = try await rename(
        fixture.mover,
        from: mounted("Album/photo.jpg", on: gone),
        to: mounted("Album/moved.jpg", on: gone))
    #expect(missingMount == .failed(.differentMounting))
}

@Test(arguments: [false, true])
func aHungFileMoverStillReportsWhenItEnds(isReal: Bool) async throws {
    let fixture = try fixture(real: isReal)
    defer { try? fixture.tearDown() }

    let stall = StalledReads()
    defer { stall.open() }
    let delayed = DelayedFileMover(base: fixture.mover, stall: stall)
    let box = OutcomeBox()
    delayed.rename(FileRenameRequest(
        from: try mounted("Album/photo.jpg", on: fixture.mount),
        to: try mounted("Album/renamed.jpg", on: fixture.mount)
    )) { box.record($0) }
    try await stall.waitForBlocked(1)
    #expect(box.count == 0, "the caller has no answer yet")
    stall.release(1)
    try await waitUntil { box.count == 1 }
    #expect(box.value == .renamed)
    #expect(try fixture.contents("Album/renamed.jpg") == "photo")
    #expect(try fixture.contents("Album/photo.jpg") == nil)

    let failingStall = StalledReads()
    defer { failingStall.open() }
    let failingDelayed = DelayedFileMover(base: fixture.mover, stall: failingStall)
    let failingBox = OutcomeBox()
    failingDelayed.rename(FileRenameRequest(
        from: try mounted("Album/existing.jpg", on: fixture.mount),
        to: try mounted("Album/renamed.jpg", on: fixture.mount)
    )) { failingBox.record($0) }
    try await failingStall.waitForBlocked(1)
    #expect(failingBox.count == 0)
    failingStall.release(1)
    try await waitUntil { failingBox.count == 1 }
    #expect(failingBox.value == .failed(.alreadyExists), "the destination is still there")
    #expect(try fixture.contents("Album/existing.jpg") == "existing")
    #expect(try fixture.contents("Album/renamed.jpg") == "photo")
    for _ in 0..<20 { await Task.yield() }
    #expect(failingBox.count == 1)
}
