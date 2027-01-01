import Foundation
import ChidoriDomain
import ChidoriServices
import TestSupport
@testable import ChidoriFileSystem

/// What the NAS doesn't say about a file, or says wrongly.
enum UnknownDetail: CaseIterable, Sendable {
    case size, negativeSize, modificationTime
}

/// A small NAS in memory. Listings, lookups, metadata, fingerprints and the
/// connection check all see the same files, so a deleted one is gone for all of
/// them. Tests can also make it answer wrongly, as during an outage.
///
/// Like the share, it finds a file or folder also under a name with other case.
///
/// Paths are relative to the volume, such as "Library/Trip/a.jpg".
final class FakeNAS: FileSystem, VolumeConnection, ContentHasher, @unchecked Sendable {
    private enum Node {
        case folder
        /// `content` stands for the bytes: equal ones have the same fingerprint.
        case file(size: Int64, modified: Int64, content: Character)
        /// Such as a symbolic link.
        case other(FileEntryKind)
    }

    struct FolderQuestion: Sendable {
        let folder: String
        let time: Int64?
        let lookupCount: Int
    }

    private let lock = NSLock()
    private var nodes: [String: Node] = ["Library": .folder] {
        didSet { spellings = nil }
    }
    /// The names in `nodes` by their lowercase form, made when they are needed. Without this, thousands
    /// of lookups of files that are gone take minutes.
    private var spellings: [String: String]?
    private var emptyListings: Set<String> = []
    private var listingErrors: [String: FileSystemError] = [:]
    private var lookupErrors: [String: FileSystemError] = [:]
    private var openErrors: [String: any Error] = [:]
    private var isConnected = true
    private var isMounted = true
    private var mountPath = testMountPath
    private var captureDates: [String: Int64?] = [:]
    private var widths: [String: Int] = [:]
    private var lookedUp: [String] = []
    private var listed: [String] = []
    private var afterListing: (@Sendable (String) -> Void)?
    private var beforeLookup: (@Sendable (String) -> Void)?
    private var beforeMetadata: (@Sendable (String) -> Void)?
    private var beforeHash: (@Sendable (String) throws -> Void)?
    private var afterReading: (@Sendable (String) -> Void)?
    private var unreadable: Set<String> = []
    private var videoError: ImageDecodingError? = .unreadable
    private var videoReads: [String] = []
    private var connectionChecks = 0
    private var lookupTimeOffset: Int64 = 0
    private var unknownDetails: [String: UnknownDetail] = [:]
    /// The modification times of the folders and the clock they come from, or nil if the NAS doesn't say them.
    private var folderTimes: [String: Int64] = [:]
    private var folderClock: FakeClock?
    private var rememberedFolderTimes: [String: Int64] = [:]
    /// What the Mac's cache still has of folders that changed, and until when.
    private var isCaching = false
    private var cachedTimes: [String: (time: Int64, until: Int64)] = [:]
    private var cachedListings: [String: (entries: [FileEntry], until: Int64)] = [:]
    private var cachedLookups: [String: (entry: FileEntry?, until: Int64)] = [:]
    /// The folders that are gone, in lowercase, and whether something has opened them since (`openName`).
    private var goneFolders: [String: Bool] = [:]
    /// What `openName` has opened, by descriptor. The volume itself is "".
    private var openNames: [Int32: String] = [:]
    private var lastOpened: Int32 = 0
    private var folderTimeErrors: [String: FileSystemError] = [:]
    private var questions: [FolderQuestion] = []
    private var beforeFolderTime: (@Sendable (String) -> Void)?

    /// Every name looked up so far.
    var lookups: [String] { lock.withLock { lookedUp } }
    /// Every folder listed so far, also if that failed.
    var listings: [String] { lock.withLock { listed } }
    /// Every folder that was asked for its modification time so far.
    var foldersAsked: [String] { lock.withLock { questions.map(\.folder) } }
    /// The same with what they said, and with how many lookups came before.
    var folderQuestions: [FolderQuestion] { lock.withLock { questions } }

    /// What stands for the bytes of a file, or nil if there is none at this path.
    func content(_ path: String) -> Character? {
        lock.withLock {
            guard case .file(_, _, let content)? = nodes[path] else {
                return nil
            }
            return content
        }
    }

    /// What a file says about itself to whoever opens it, or nil if there is none at this path.
    func seenFile(_ path: String) -> PictureSource.SeenFile? {
        lock.withLock {
            guard case .file(let size, let modified, _)? = nodes[path] else {
                return nil
            }
            return PictureSource.SeenFile(size: size, modifiedAt: modified)
        }
    }

    // MARK: - Changing files

    func addFolders(_ paths: String...) {
        lock.withLock {
            for path in paths {
                if nodes[path] == nil { touchFolder(of: path) }
                nodes[path] = .folder
                folderTimes[path] = folderClock?.nowMilliseconds()
            }
        }
    }

    // MARK: - The times of folders

    /// From now on, the NAS says when something directly in a folder was last created, deleted, renamed or
    /// moved, by this clock. Overwriting a file changes no folder's time. All folders are a day old. Nil
    /// ends that, and then every check lists all folders.
    func tellFolderTimes(by clock: FakeClock?) {
        lock.withLock {
            folderClock = clock
            guard let clock else { return }
            for (path, node) in nodes {
                if case .folder = node { folderTimes[path] = clock.nowMilliseconds() - 24 * 60 * 60 * 1_000 }
            }
        }
    }

    /// Gives a folder this time, as some programs do and a wrong clock.
    func setFolderTime(_ time: Int64, of path: String) {
        lock.withLock { folderTimes[path] = time }
    }

    func folderTime(_ path: String) -> Int64? { lock.withLock { folderTimes[path] } }

    /// Answers with this time, whatever happens on the NAS, as the Mac's cache does for a while. Nil ends that.
    func rememberFolderTime(_ time: Int64?, of path: String) {
        lock.withLock { rememberedFolderTimes[path] = time }
    }

    func forgetRememberedFolderTimes() {
        lock.withLock { rememberedFolderTimes = [:] }
    }

    func failFolderTime(of path: String, _ error: FileSystemError?) {
        lock.withLock { folderTimeErrors[path] = error }
    }

    func setBeforeFolderTime(_ action: (@Sendable (String) -> Void)?) {
        lock.withLock { beforeFolderTime = action }
    }

    /// From now on, a changed folder has its old time for 10 seconds and its old listing for 40, as measured
    /// on the real NAS (docs/benchmarks/folder-times.md). Overwriting a file changes neither.
    func cacheFolders(_ isOn: Bool) {
        lock.withLock {
            isCaching = isOn
            (cachedTimes, cachedListings) = ([:], [:])
        }
    }

    /// For 10 seconds, this folder alone says the time that it has now, whatever changes in it. So it is on the
    /// Mac after anything, such as Finder, has asked for it.
    func cacheFolderTime(of path: String) {
        lock.withLock {
            guard let folderClock, let time = folderTimes[path] else { return }
            cachedTimes[path] = (time, folderClock.nowMilliseconds() + 10_000)
        }
    }

    /// Looking up this name says what it says now, as after anything on the Mac has looked at it: for 31.3
    /// seconds, the longest measured, if something is there, and for 3 if nothing is (docs/benchmarks/folder-times.md).
    /// Then nothing is in it either, if it was a folder. Reading a file is always up to date.
    /// - Throws: `NoClock` without `tellFolderTimes`, because then this would never end.
    func cacheLookup(of path: String) throws {
        try lock.withLock {
            guard let folderClock else { throw NoClock() }
            let entry = try whatIsThere(path)
            cachedLookups[path] = (entry, folderClock.nowMilliseconds() + (entry == nil ? 3_000 : 31_300))
        }
    }

    struct NoClock: Error {}

    /// Call it before the change. Only for use while the lock is held.
    private func touchFolder(of path: String) {
        guard let folderClock, let slash = path.lastIndex(of: "/") else { return }
        let folder = String(path[..<slash])
        let now = folderClock.nowMilliseconds()
        if isCaching, case .folder = nodes[folder] {
            if let time = folderTimes[folder], now >= cachedTimes[folder]?.until ?? 0 {
                cachedTimes[folder] = (time, now + 10_000)
            }
            if now >= cachedListings[folder]?.until ?? 0 {
                cachedListings[folder] = (entries(in: folder), now + 40_000)
            }
        }
        folderTimes[folder] = now
    }

    /// Only for use while the lock is held.
    private func timeOfFolder(_ name: String) -> Int64? {
        guard let folderClock else { return nil }
        if let time = rememberedFolderTimes[name] { return time }
        if let cached = cachedTimes[name], folderClock.nowMilliseconds() < cached.until { return cached.time }
        return folderTimes[name]
    }

    func folderModificationTime(atPath path: String) throws -> Int64? {
        let name = relative(path)
        lock.withLock { beforeFolderTime }?(name)
        let error = lock.withLock {
            questions.append(FolderQuestion(
                folder: name, time: timeOfFolder(name), lookupCount: lookedUp.count
            ))
            return folderTimeErrors[name]
        }
        if let error { throw error }
        switch node(path) {
        case nil: throw FileSystemError.notFound
        case .file, .other: throw FileSystemError.notDirectory
        case .folder:
            return lock.withLock { timeOfFolder(name) }
        }
    }

    func addFile(_ path: String, size: Int64 = 100, modified: Int64 = 1_000, content: Character = "a") {
        lock.withLock {
            if nodes[path] == nil { touchFolder(of: path) }
            nodes[path] = .file(size: size, modified: modified, content: content)
        }
    }

    /// Adds what is neither a file nor a folder.
    func addEntry(_ path: String, _ kind: FileEntryKind) {
        lock.withLock { nodes[path] = .other(kind) }
    }

    /// Sets the capture date that metadata reads return for one file.
    func setCaptureDate(_ date: Int64?, of path: String) {
        // Assigning nil would remove the entry, but here nil is a value.
        lock.withLock { _ = captureDates.updateValue(date, forKey: path) }
    }

    /// Sets the width that metadata reads return for one photo. All others have the same.
    func setWidth(_ width: Int, of path: String) {
        lock.withLock { widths[path] = width }
    }

    /// Makes a file impossible to decode, such as one that is still being copied.
    func setUnreadable(_ path: String, _ isUnreadable: Bool = true) {
        lock.withLock {
            if isUnreadable { unreadable.insert(path) } else { unreadable.remove(path) }
        }
    }

    /// Sets why no video can be read, or nil if all can. Without this, all are damaged.
    func setVideoError(_ error: ImageDecodingError?) {
        lock.withLock { videoError = error }
    }

    /// The videos that were tried to read since the last call, and how many connection
    /// checks read a file.
    func takeVideoReads() -> (paths: [String], connectionChecks: Int) {
        lock.withLock {
            defer { (videoReads, connectionChecks) = ([], 0) }
            return (videoReads, connectionChecks)
        }
    }

    /// Deletes a file, or a folder with everything inside it.
    func remove(_ path: String) {
        lock.withLock {
            if nodes[path] != nil { touchFolder(of: path) }
            for (key, node) in nodes where key == path || key.hasPrefix(path + "/") {
                if case .folder = node { goneFolders[key.lowercased()] = false }
            }
            nodes = nodes.filter { $0.key != path && !$0.key.hasPrefix(path + "/") }
        }
    }

    /// Renames or moves a file, or a folder with everything inside it.
    func move(_ path: String, to newPath: String) {
        lock.withLock {
            touchFolder(of: path)
            touchFolder(of: newPath)
            for (key, node) in nodes where key == path || key.hasPrefix(path + "/") {
                if case .folder = node { goneFolders[key.lowercased()] = false }
                nodes[key] = nil
                nodes[newPath + key.dropFirst(path.count)] = node
                if let time = folderTimes.removeValue(forKey: key) {
                    folderTimes[newPath + key.dropFirst(path.count)] = time
                }
                if unreadable.remove(key) != nil {
                    unreadable.insert(newPath + key.dropFirst(path.count))
                }
                if let date = captureDates.removeValue(forKey: key) {
                    captureDates.updateValue(date, forKey: newPath + key.dropFirst(path.count))
                }
            }
        }
    }

    // MARK: - Answering wrongly

    /// Makes listings of a folder come back empty, without an error.
    func listAsEmpty(_ path: String, _ isEmpty: Bool = true) {
        lock.withLock {
            if isEmpty { emptyListings.insert(path) } else { emptyListings.remove(path) }
        }
    }

    func failListing(of path: String, _ error: FileSystemError?) {
        lock.withLock { listingErrors[path] = error }
    }

    func failLookup(of path: String, _ error: FileSystemError?) {
        lock.withLock { lookupErrors[path.lowercased()] = error }
    }

    /// Opening this name fails, which reading it needs, too. Looking it up still says what is there, as for a file
    /// without permission or one that another program on this Mac has locked.
    ///
    /// - Parameter error: `FileSystemError.notFound` as long as the Mac doesn't know the name: then it says that for
    ///   any reason (docs/benchmarks/folder-times.md).
    func failOpening(of path: String, _ error: (any Error)?) {
        lock.withLock { openErrors[path.lowercased()] = error }
    }

    /// Makes lookups of one name report another modification time than listings.
    func shiftLookupTimes(by milliseconds: Int64) {
        lock.withLock { lookupTimeOffset = milliseconds }
    }

    /// Makes listings and lookups of a file leave out its size or modification time.
    /// Nil makes them complete again.
    func setUnknownDetail(_ detail: UnknownDetail?, of path: String) {
        lock.withLock { unknownDetails[path] = detail }
    }

    /// Only for use while the lock is held.
    private func fileEntry(_ path: String, name: String, size: Int64, modified: Int64) -> FileEntry {
        let detail = unknownDetails[path]
        return FileEntry(
            name: name,
            kind: .regularFile,
            fileSize: detail == .size ? nil : detail == .negativeSize ? -1 : size,
            modifiedAt: detail == .modificationTime ? nil : modified
        )
    }

    /// During an outage nothing is found, although the share is still mounted.
    func setConnected(_ value: Bool) {
        lock.withLock { isConnected = value }
    }

    /// Whether macOS still has the share. Without it, nothing can be read at all.
    func setMounted(_ value: Bool) {
        lock.withLock { isMounted = value }
    }

    /// macOS chooses another path if something is left at the usual one.
    func setMountPath(_ path: String) {
        lock.withLock { mountPath = path }
    }

    func setAfterListing(_ action: (@Sendable (String) -> Void)?) {
        lock.withLock { afterListing = action }
    }

    func setBeforeLookup(_ action: (@Sendable (String) -> Void)?) {
        lock.withLock { beforeLookup = action }
    }

    /// Runs `action` at the start of every metadata read, with the file's path.
    func setBeforeMetadata(_ action: (@Sendable (String) -> Void)?) {
        lock.withLock { beforeMetadata = action }
    }

    /// Runs `action` at the start of every fingerprint, which fails if it throws.
    func setBeforeHash(_ action: (@Sendable (String) throws -> Void)?) {
        lock.withLock { beforeHash = action }
    }

    /// Runs `action` with the file's path once its bytes were read for a
    /// fingerprint, before the file is looked at again.
    func setAfterReading(_ action: (@Sendable (String) -> Void)?) {
        lock.withLock { afterReading = action }
    }

    // MARK: - Ports

    /// The path on the volume, spelled as the file or folder there is.
    private func relative(_ path: String) -> String {
        lock.withLock { spelled(String(path.dropFirst(mountPath.count + 1))) }
    }

    /// Only for use while the lock is held.
    private func spelled(_ name: String) -> String {
        guard nodes[name] == nil else {
            return name
        }
        let known = spellings ?? Dictionary(nodes.keys.map { ($0.lowercased(), $0) }) { first, _ in first }
        spellings = known
        return known[name.lowercased()] ?? name
    }

    private func node(_ path: String) -> Node? {
        let name = relative(path)
        return lock.withLock { isConnected ? nodes[name] : nil }
    }

    func listDirectory(atPath path: String) throws -> [FileEntry] {
        let folder = relative(path)
        lock.withLock { listed.append(folder) }
        defer { lock.withLock { afterListing }?(folder) }
        if let error = lock.withLock({ listingErrors[folder] }) {
            throw error
        }
        // `LocalFileSystem` looks the folder up first, so what the Mac takes for gone can't be listed.
        if lock.withLock({ isRememberedAsGone(aboveOf: folder + "/") }) { throw FileSystemError.notFound }
        switch node(path) {
        case nil: throw FileSystemError.notFound
        case .file, .other: throw FileSystemError.notDirectory
        case .folder: break
        }
        return lock.withLock {
            guard !emptyListings.contains(folder) else {
                return []
            }
            if let cached = cachedListings[folder], let now = folderClock?.nowMilliseconds(), now < cached.until {
                return cached.entries
            }
            return entries(in: folder)
        }
    }

    /// Only for use while the lock is held.
    private func entries(in folder: String) -> [FileEntry] {
        nodes.compactMap { key, node in
            guard key.hasPrefix(folder + "/") else {
                return nil
            }
            let name = String(key.dropFirst(folder.count + 1))
            guard !name.contains("/") else {
                return nil
            }
            switch node {
            case .folder:
                return FileEntry(name: name, kind: .directory)
            case .file(let size, let modified, _):
                return fileEntry(key, name: name, size: size, modified: modified)
            case .other(let kind):
                return FileEntry(name: name, kind: kind)
            }
        }
        .sorted { $0.name < $1.name }
    }

    func entryKind(atPath path: String) throws -> FileEntryKind? {
        try entry(atPath: path)?.kind
    }

    func entry(atPath path: String) throws -> FileEntry? {
        let name = noteLookup(of: path)
        return try lock.withLock { try lookUp(name, isWholePath: true) }
    }

    /// Counts it, and runs `beforeLookup`. Returns the path on the volume.
    private func noteLookup(of path: String) -> String {
        let name = relative(path)
        lock.withLock { beforeLookup }?(name)
        lock.withLock { lookedUp.append(name) }
        // `beforeLookup` can have changed what is there, and so how it is spelled.
        return relative(path)
    }

    /// Looks a name up as the Mac does. Only for use while the lock is held.
    /// - Parameter isWholePath: Whether each folder in it is looked up, too. Otherwise the last one was opened.
    private func lookUp(_ name: String, isWholePath: Bool) throws -> FileEntry? {
        if let error = lookupErrors[name.lowercased()] { throw error }
        if isWholePath, isRememberedAsGone(aboveOf: name) { return nil }
        if let cached = cachedLookup(name) { return cached.entry }
        return try whatIsThere(name)
    }

    /// Only for use while the lock is held.
    private func cachedLookup(_ name: String) -> (entry: FileEntry?, until: Int64)? {
        guard let cached = cachedLookups[name], let now = folderClock?.nowMilliseconds(), now < cached.until else {
            return nil
        }
        return cached
    }

    /// Whether the Mac still says that a folder above this isn't there. Only for use while the lock is held.
    private func isRememberedAsGone(aboveOf name: String) -> Bool {
        name.indices.contains { index in
            guard name[index] == "/", let cached = cachedLookup(String(name[..<index])) else { return false }
            return cached.entry == nil
        }
    }

    /// What the NAS itself says. Only for use while the lock is held.
    private func whatIsThere(_ name: String) throws -> FileEntry? {
        guard isConnected else { return nil }
        let fileName = String(name.split(separator: "/").last ?? "")
        switch nodes[name] {
        case nil:
            // Nothing can be below a file, but this says nothing about the name itself.
            switch nodes[String(name.dropLast(fileName.count + 1))] {
            case .file, .other: throw FileSystemError.notDirectory
            case .folder, nil: return nil
            }
        case .folder: return FileEntry(name: fileName, kind: .directory)
        case .other(let kind): return FileEntry(name: fileName, kind: kind)
        case .file(let size, let modified, _):
            return fileEntry(name, name: fileName, size: size, modified: modified + lookupTimeOffset)
        }
    }

    /// Runs the code of the app with the answers that macOS gives about a NAS (`openName`).
    func openedEntry(atPath path: String, onVolumeAt mountPath: String) throws -> FileEntry? {
        try OpeningNames(nas: self, path: noteLookup(of: path))
            .openedEntry(atPath: path, onVolumeAt: mountPath)
    }

    /// One `openedEntry`, which counts as one lookup.
    private struct OpeningNames: NameCalls {
        let nas: FakeNAS
        /// The whole path on the volume.
        let path: String

        func open(_ name: String, in folder: Int32?) throws -> Int32 { try nas.openName(name, in: folder, of: path) }
        func entry(of opened: Int32, name: String) throws -> FileEntry { try nas.entry(ofOpened: opened) }
        func close(_ opened: Int32) { nas.lock.withLock { nas.openNames[opened] = nil } }

        func lookUp(_ name: String, in folder: Int32?) throws -> FileEntry? {
            try nas.lock.withLock {
                try nas.lookUp(nas.name(name, in: folder) ?? path, isWholePath: folder == nil)
            }
        }
    }

    /// The path on the volume, or nil without a folder. Only for use while the lock is held.
    private func name(_ name: String, in folder: Int32?) -> String? {
        guard let folder = folder.flatMap({ openNames[$0] }) else { return nil }
        return spelled(folder.isEmpty ? name : folder + "/" + name)
    }

    /// Opens a name with the answers that were measured on the real NAS (docs/benchmarks/folder-times.md):
    ///
    /// - What the Mac remembers about the name itself doesn't count, but what it does about the folders above.
    /// - A folder that is gone can still be opened, except for the first time.
    /// - An error is the same as if nothing was there.
    private func openName(_ name: String, in folder: Int32?, of path: String) throws -> Int32 {
        try lock.withLock {
            let isVolume = folder == nil && name == mountPath
            let place = isVolume ? "" : self.name(name, in: folder) ?? path
            if !isVolume {
                if folder == nil, isRememberedAsGone(aboveOf: place) { throw FileSystemError.notFound }
                guard lookupErrors[place.lowercased()] == nil else { throw FileSystemError.notFound }
                if let error = openErrors[place.lowercased()] { throw error }
                if let entry = try whatIsThere(place) {
                    if entry.kind == .symlink { throw FileSystemError.ioFailure(ELOOP) }
                    // The Mac knows by now that it is there.
                    if let cached = cachedLookups[place], cached.entry == nil { cachedLookups[place] = nil }
                } else if goneFolders[place.lowercased()] != true {
                    if goneFolders[place.lowercased()] != nil { goneFolders[place.lowercased()] = true }
                    throw FileSystemError.notFound
                }
            }
            lastOpened += 1
            openNames[lastOpened] = place
            return lastOpened
        }
    }

    private func entry(ofOpened opened: Int32) throws -> FileEntry {
        try lock.withLock {
            guard let name = openNames[opened], let entry = try whatIsThere(name) else {
                throw FileSystemError.notFound
            }
            return entry
        }
    }

    /// Whether everything that was opened is closed again.
    var hasClosedEverything: Bool { lock.withLock { openNames.isEmpty } }

    func currentMount(of volume: Volume) -> VolumeMount? {
        lock.withLock { isMounted ? VolumeMount(path: mountPath, sessionID: 1) : nil }
    }

    func readFirstBytes(atPath path: String) -> UncachedReadResult {
        lock.withLock { connectionChecks += 1 }
        guard lock.withLock({ isConnected }), canBeOpened(path) else {
            return .failed
        }
        if case .file(let size, _, _) = node(path), size > 0 {
            return .succeeded
        }
        return .gone
    }

    private func canBeOpened(_ path: String) -> Bool {
        let name = relative(path).lowercased()
        return lock.withLock { openErrors[name] == nil }
    }

    /// Reads the details of the photos and videos on this NAS.
    var decoder: FakeDecoder {
        FakeDecoder(photo: { try self.photo(atPath: $0) }, video: { path, _ in try self.video(atPath: path) })
    }

    private func photo(atPath path: String) throws -> PhotoMetadata {
        let relativePath = relative(path)
        lock.withLock { beforeMetadata }?(relativePath)
        guard case .file = node(path), canBeOpened(path), !lock.withLock({ unreadable.contains(relativePath) }) else {
            throw ImageDecodingError.unreadable
        }
        let captureDate = lock.withLock { captureDates[relativePath] ?? 100 }
        let width = lock.withLock { widths[relativePath] ?? 100 }
        return try PhotoMetadata(captureDate: captureDate, width: width, height: 50, orientation: .up)
    }

    private func video(atPath path: String) throws -> VideoMetadata {
        let relativePath = relative(path)
        let error = lock.withLock {
            videoReads.append(relativePath)
            return videoError
        }
        if let error {
            throw error
        }
        guard case .file = node(path) else {
            throw ImageDecodingError.unreadable
        }
        return try VideoMetadata(
            captureDate: 200, width: 640, height: 480, durationMilliseconds: 3_000, codec: "h264"
        )
    }

    func quickFingerprint(atPath path: String, size: Int64, modifiedAt: Int64) throws -> ContentFingerprint {
        try lock.withLock { beforeHash }?(relative(path))
        guard canBeOpened(path) else { throw ContentHashingError.permissionDenied }
        /// Looks at the file and returns its time and content if it is the expected one.
        func look() throws -> (modifiedAt: Int64, content: Character) {
            switch node(path) {
            case nil: throw ContentHashingError.notFound
            case .folder, .other: throw ContentHashingError.notRegularFile
            case .file(let nodeSize, let modified, let content):
                guard nodeSize == size, KnownFile.isSameTime(modified, modifiedAt) else {
                    throw ContentHashingError.fileChanged
                }
                return (modified, content)
            }
        }
        let read = try look()
        lock.withLock { afterReading }?(relative(path))
        guard try look().modifiedAt == read.modifiedAt else {
            throw ContentHashingError.fileChanged
        }
        return try fingerprint(read.content, size: size)
    }
}
