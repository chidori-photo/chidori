import Foundation
import GRDB
import Testing
import CatalogDefaults
import ChidoriDomain
import ChidoriServices
@testable import ChidoriPersistence

let testMountPath = "/Volumes/TestShare"

let testRootPath = "Library"

struct TestMountResolver: VolumeMountResolver {
    let paths: [String: String]

    func mountPath(for volume: Volume) -> String? {
        paths[volume.identity.canonicalKey]
    }
}

final class SwitchableMountResolver: VolumeMountResolver, @unchecked Sendable {
    private let lock = NSLock()
    private var currentPath: String?

    init(path: String?) {
        currentPath = path
    }

    func setPath(_ path: String?) {
        lock.lock()
        currentPath = path
        lock.unlock()
    }

    func mountPath(for volume: Volume) -> String? {
        lock.lock()
        defer { lock.unlock() }
        return currentPath
    }
}

/// A volume that is mounted while `mountResolver` finds it. Tests can also
/// mount it again, or choose how reads of known files end.
final class FakeVolumeConnection: VolumeConnection, @unchecked Sendable {
    private let mountResolver: any VolumeMountResolver
    private let lock = NSLock()
    private var sessionID: UInt64 = 1
    private var defaultResult = UncachedReadResult.succeeded
    private var results: [String: UncachedReadResult] = [:]
    private var paths: [String] = []
    private var beforeMountLookup: (@Sendable () -> Void)?
    private var beforeRead: (@Sendable () -> Void)?

    init(mountResolver: any VolumeMountResolver) {
        self.mountResolver = mountResolver
    }

    /// The files read by connection checks so far.
    var readPaths: [String] { lock.withLock { paths } }

    /// Runs `action` at the start of every mount lookup, for example to block it.
    func setBeforeMountLookup(_ action: @escaping @Sendable () -> Void) {
        lock.withLock { beforeMountLookup = action }
    }

    /// Runs `action` at the start of every read of a known file.
    func setBeforeRead(_ action: @escaping @Sendable () -> Void) {
        lock.withLock { beforeRead = action }
    }

    /// Gives the volume a new mount, as after a disconnect that is over.
    func remount() {
        lock.withLock { sessionID += 1 }
    }

    /// Sets how reads end, for one path or for all paths without their own result.
    func setResult(_ result: UncachedReadResult, atPath path: String? = nil) {
        lock.withLock {
            if let path {
                results[path] = result
            } else {
                defaultResult = result
            }
        }
    }

    func currentMount(of volume: Volume) -> VolumeMount? {
        lock.withLock { beforeMountLookup }?()
        return mountResolver.mountPath(for: volume).map { path in
            VolumeMount(path: path, sessionID: lock.withLock { sessionID })
        }
    }

    func readFirstBytes(atPath path: String) -> UncachedReadResult {
        lock.withLock { beforeRead }?()
        return lock.withLock {
            paths.append(path)
            return results[path] ?? defaultResult
        }
    }
}

final class DisconnectingDecoder: ImageDecoder, @unchecked Sendable {
    private let resolver: SwitchableMountResolver

    init(resolver: SwitchableMountResolver) {
        self.resolver = resolver
    }

    func photoMetadata(atPath path: String) throws -> PhotoMetadata {
        resolver.setPath(nil)
        throw ImageDecodingError.unreadable
    }

    func videoMetadata(atPath path: String, cancellation: ReadCancellation) throws -> VideoMetadata {
        resolver.setPath(nil)
        throw ImageDecodingError.unreadable
    }
}

struct FixedClock: CatalogClock {
    let value: Int64

    func awakeTime() -> Duration { .zero }
    func nowMilliseconds() -> Int64 {
        value
    }
}

/// Folders with the entries a test gives them. One that only its parent's listing
/// shows is empty.
final class TestFileSystem: FileSystem, @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [String: [FileEntry]] = [:]
    private var failures: [String: FileSystemError] = [:]
    private var listed: [String] = []
    private var beforeFailure: (@Sendable (String) -> Void)?
    private var beforeListing: (@Sendable (String) -> Void)?
    private var beforeEntry: (@Sendable (String) -> Void)?

    /// Runs `action` at the start of every listing, with its path.
    func setBeforeListing(_ action: @escaping @Sendable (String) -> Void) {
        lock.withLock { beforeListing = action }
    }

    /// Runs `action` at the start of every single-name lookup, with its path.
    func setBeforeEntry(_ action: @escaping @Sendable (String) -> Void) {
        lock.withLock { beforeEntry = action }
    }

    func setBeforeFailure(_ action: (@Sendable (String) -> Void)?) {
        lock.lock()
        beforeFailure = action
        lock.unlock()
    }

    func set(_ path: String, _ entries: [FileEntry]) {
        lock.lock()
        self.entries[path] = entries
        lock.unlock()
    }

    func fail(_ path: String, _ error: FileSystemError) {
        lock.lock()
        failures[path] = error
        lock.unlock()
    }

    func clearFailure(_ path: String) {
        lock.lock()
        failures.removeValue(forKey: path)
        lock.unlock()
    }

    func listDirectory(atPath path: String) throws -> [FileEntry] {
        lock.withLock { beforeListing }?(path)
        lock.lock()
        listed.append(path)
        let failure = failures[path]
        let known = entries[path]
        let listedKind = listedEntry(atPath: path)?.kind
        let hook = failure == nil ? nil : beforeFailure
        lock.unlock()
        if let failure {
            hook?(path)
            throw failure
        }
        if let known {
            return known.sorted { $0.name < $1.name }
        }
        switch listedKind {
        case .directory: return []
        case nil: throw FileSystemError.notFound
        default: throw FileSystemError.notDirectory
        }
    }

    /// What the parent's listing shows. Only for use while the lock is held.
    private func listedEntry(atPath path: String) -> FileEntry? {
        entries[Self.parent(of: path)]?.first { path.hasSuffix("/" + $0.name) }
    }

    private static func parent(of path: String) -> String {
        String(path[..<(path.lastIndex(of: "/") ?? path.startIndex)])
    }

    /// Finds what the parent's listing shows, unless listing the path itself
    /// says that it is gone.
    func entryKind(atPath path: String) throws -> FileEntryKind? {
        try entry(atPath: path)?.kind
    }

    func entry(atPath path: String) throws -> FileEntry? {
        lock.withLock { beforeEntry }?(path)
        return try lock.withLock {
            switch failures[path] {
            case .notFound: return nil
            case .notDirectory:
                let name = String(path.split(separator: "/").last ?? "")
                return FileEntry(name: name, kind: .regularFile)
            default: break
            }
            let parent = Self.parent(of: path)
            if entries[parent] == nil, let kind = listedEntry(atPath: parent)?.kind, kind != .directory {
                throw FileSystemError.notDirectory
            }
            return listedEntry(atPath: path)
        }
    }

    var listedPaths: [String] {
        lock.lock()
        defer { lock.unlock() }
        return listed
    }
}

final class TestDecoder: ImageDecoder, @unchecked Sendable {
    private let lock = NSLock()
    private var photoError: ImageDecodingError?
    private var videoError: ImageDecodingError?
    private var photoCancellationPath: String?
    private var photoPaths: [String] = []
    private var videoPaths: [String] = []

    func setPhotoError(_ error: ImageDecodingError?) {
        lock.lock()
        photoError = error
        lock.unlock()
    }

    func setVideoError(_ error: ImageDecodingError?) {
        lock.lock()
        videoError = error
        lock.unlock()
    }

    func setPhotoCancellationPath(_ path: String?) {
        lock.lock()
        photoCancellationPath = path
        lock.unlock()
    }

    private func beginPhoto(_ path: String) -> (ImageDecodingError?, String?) {
        lock.lock()
        defer { lock.unlock() }
        photoPaths.append(path)
        return (photoError, photoCancellationPath)
    }

    private func beginVideo(_ path: String) -> ImageDecodingError? {
        lock.lock()
        defer { lock.unlock() }
        videoPaths.append(path)
        return videoError
    }

    func photoMetadata(atPath path: String) throws -> PhotoMetadata {
        let (error, cancellationPath) = beginPhoto(path)
        if let cancellationPath, path.hasSuffix(cancellationPath) {
            throw CancellationError()
        }
        if let error {
            throw error
        }
        if path.hasSuffix("broken.jpg") {
            throw ImageDecodingError.invalidMetadata
        }
        return try PhotoMetadata(
            captureDate: 100,
            width: 100,
            height: 50,
            orientation: .up
        )
    }

    func videoMetadata(atPath path: String, cancellation: ReadCancellation) throws -> VideoMetadata {
        let error = beginVideo(path)
        if let error {
            throw error
        }
        if path.hasSuffix("broken.mkv") {
            throw ImageDecodingError.unreadable
        }
        return try VideoMetadata(
            captureDate: 222,
            width: 640,
            height: 480,
            durationMilliseconds: 3_000,
            codec: "h264"
        )
    }

    var photoCallPaths: [String] {
        lock.lock()
        defer { lock.unlock() }
        return photoPaths
    }

    var videoCallPaths: [String] {
        lock.lock()
        defer { lock.unlock() }
        return videoPaths
    }
}

final class RecordingWriter: CatalogWriter, @unchecked Sendable {
    private let base: CatalogDatabase
    private let lock = NSLock()
    private var batches: [Int] = []
    private var interruptFailure = false
    private var mediaFailure: CatalogError?
    private var writesLeft: Int?
    private var refusals = 0
    private var beforeMatch: (@Sendable () -> Void)?
    private var afterFolderFailure: (@Sendable () -> Void)?
    private var fingerprintedIDs: [Int64] = []
    private var afterFingerprint: (@Sendable () -> Void)?

    /// The items whose fingerprints were saved alone, in that order.
    var itemsWithSavedFingerprint: [Int64] { lock.withLock { fingerprintedIDs } }

    /// Runs `action` after each of these, while the indexer waits for the catalog.
    func setAfterFingerprint(_ action: (@Sendable () -> Void)?) {
        lock.withLock { afterFingerprint = action }
    }

    /// Runs `action` as soon as the catalog has the failure of a folder.
    func setAfterFolderFailure(_ action: @escaping @Sendable () -> Void) {
        lock.withLock { afterFolderFailure = action }
    }

    /// Runs `action` right before an item takes over the place of a new
    /// one. By then the indexer has decided, so this is what the user does at
    /// the last moment.
    func setBeforeMatch(_ action: (@Sendable () -> Void)?) {
        lock.withLock { beforeMatch = action }
    }

    init(base: CatalogDatabase) {
        self.base = base
    }

    /// How many matches the catalog refused, for example because of two labels.
    var refusedMatches: Int { lock.withLock { refusals } }

    var batchSizes: [Int] {
        lock.lock()
        defer { lock.unlock() }
        return batches
    }

    func setInterruptFailure(_ value: Bool) {
        lock.lock()
        interruptFailure = value
        lock.unlock()
    }

    /// Makes every media write fail, as with a full disk.
    func setMediaFailure(_ error: CatalogError?) {
        lock.withLock { mediaFailure = error }
    }

    /// Lets only so many more writes of items and folders through, as if chidori
    /// quit after them. Nil lets all through.
    func setWritesLeft(_ count: Int?) {
        lock.withLock { writesLeft = count }
    }

    private func countWrite() throws {
        try lock.withLock {
            guard let count = writesLeft else { return }
            guard count > 0 else { throw CatalogError.storageFailure }
            writesLeft = count - 1
        }
    }

    func addRootFolder(_ command: AddRootFolderCommand) throws -> RootFolder {
        try base.addRootFolder(command)
    }

    func applyIndexScopePlan(_ plan: IndexScopePlan, scope: IndexScope) throws -> IndexJob {
        try base.applyIndexScopePlan(plan, scope: scope)
    }

    func registerSubtreeFoldersAndQueueScope(
        volumeID: Int64,
        rootID: Int64,
        newFolders: [NewFolderPath],
        selectedPaths: [RelativePath]
    ) throws -> SubtreeScopeResult {
        try base.registerSubtreeFoldersAndQueueScope(
            volumeID: volumeID,
            rootID: rootID,
            newFolders: newFolders,
            selectedPaths: selectedPaths
        )
    }

    func queueAutomaticIndexJob() throws -> IndexJob? {
        try base.queueAutomaticIndexJob()
    }

    func discardAutomaticIndexJob() throws -> Bool {
        try base.discardAutomaticIndexJob()
    }

    func startNextIndexJob() throws -> IndexJob? {
        try base.startNextIndexJob()
    }

    func interruptActiveIndexJob() throws -> IndexJob? {
        lock.lock()
        let shouldFail = interruptFailure
        lock.unlock()
        if shouldFail {
            throw CatalogError.storageFailure
        }
        return try base.interruptActiveIndexJob()
    }

    func abandonActiveIndexJob() throws -> IndexJob? {
        try base.abandonActiveIndexJob()
    }

    func completeActiveIndexJob() throws -> IndexJob? {
        try base.completeActiveIndexJob()
    }

    func markFolderIndexed(folderID: Int64, checkedAt: Int64) throws -> Folder {
        try base.markFolderIndexed(folderID: folderID, checkedAt: checkedAt)
    }

    func recordFolderCheck(folderID: Int64, checkedAt: Int64) throws -> Folder {
        try base.recordFolderCheck(folderID: folderID, checkedAt: checkedAt)
    }

    func recordScheduledRescan(volumeID: Int64, at time: Int64, isComplete: Bool) throws {
        try base.recordScheduledRescan(volumeID: volumeID, at: time, isComplete: isComplete)
    }

    func recordFolderFailure(folderID: Int64, failure: FolderFailure) throws -> Set<Int64> {
        let stopped = try base.recordFolderFailure(folderID: folderID, failure: failure)
        lock.withLock { afterFolderFailure }?()
        return stopped
    }

    func markFolderMissing(folderID: Int64) throws -> Set<Int64> {
        try countWrite()
        return try base.markFolderMissing(folderID: folderID)
    }

    func upsertFolder(
        volumeID: Int64,
        parentID: Int64?,
        path: RelativePath,
        otherName: String?,
        foundBy finder: FolderFinder
    ) throws -> Folder {
        try countWrite()
        return try base.upsertFolder(
            volumeID: volumeID,
            parentID: parentID,
            path: path,
            otherName: otherName,
            foundBy: finder
        )
    }

    func addSubfolders(_ listed: [ListedSubfolder], to folderID: Int64) throws -> FolderWithSubfolders {
        try base.addSubfolders(listed, to: folderID)
    }

    func upsertMediaItems(_ drafts: [MediaItemDraft]) throws {
        lock.lock()
        batches.append(drafts.count)
        let failure = mediaFailure
        lock.unlock()
        if let failure {
            throw failure
        }
        try countWrite()
        try base.upsertMediaItems(drafts)
    }

    func markMediaItemsMissing(ids: [Int64]) throws {
        try countWrite()
        try base.markMediaItemsMissing(ids: ids)
    }

    func adoptMissingMediaItem(_ item: MediaItem) throws -> MediaItem {
        try base.adoptMissingMediaItem(item)
    }

    func applyRenameMoveAdoptions(
        markingMissingIDs: [Int64],
        adoptions: [RenameMoveAdoption]
    ) throws -> [MediaItem] {
        if !adoptions.isEmpty {
            lock.withLock { beforeMatch }?()
        }
        try countWrite()
        let adopted = try base.applyRenameMoveAdoptions(
            markingMissingIDs: markingMissingIDs,
            adoptions: adoptions
        )
        lock.withLock { refusals += adoptions.count - adopted.count }
        return adopted
    }

    func markFolderStale(folderID: Int64) throws -> Folder {
        try base.markFolderStale(folderID: folderID)
    }

    func setFolderColorLabel(folderID: Int64, label: Label?) throws -> Folder {
        try base.setFolderColorLabel(folderID: folderID, label: label)
    }

    func setLabelName(_ name: LabelName?, for label: Label) throws -> LabelNames {
        try base.setLabelName(name, for: label)
    }

    func setMediaItemColorLabels(
        _ shown: [MediaItem], label: Label?
    ) throws -> (items: [MediaItem], change: ColorLabelChange) {
        try base.setMediaItemColorLabels(shown, label: label)
    }

    func setMediaItemRatings(
        _ shown: [MediaItem], rating: Rating
    ) throws -> (items: [MediaItem], change: RatingChange) {
        try base.setMediaItemRatings(shown, rating: rating)
    }

    func addKeywords(
        _ choices: [KeywordChoice], moving moves: [KeywordMove], to shown: [MediaItem]
    ) throws -> KeywordChange {
        try base.addKeywords(choices, moving: moves, to: shown)
    }

    func removeKeyword(_ keywordID: Int64, from shown: [MediaItem]) throws -> KeywordChange {
        try base.removeKeyword(keywordID, from: shown)
    }

    func moveKeyword(_ keywordID: Int64, into parentID: Int64?) throws -> KeywordChange {
        try base.moveKeyword(keywordID, into: parentID)
    }

    func renameKeyword(_ keywordID: Int64, to name: KeywordName) throws -> KeywordRename {
        try base.renameKeyword(keywordID, to: name)
    }

    func deleteKeyword(_ keywordID: Int64) throws -> KeywordChange {
        try base.deleteKeyword(keywordID)
    }

    func undo(_ change: AnnotationChange) throws -> UndoneChange {
        try base.undo(change)
    }

    func createSmartCollection(
        named name: CollectionName, rules: RuleTree, inFolder folderID: Int64?
    ) throws -> SmartCollection {
        try base.createSmartCollection(named: name, rules: rules, inFolder: folderID)
    }

    func moveSmartCollection(_ id: Int64, toFolder folderID: Int64?) throws {
        try base.moveSmartCollection(id, toFolder: folderID)
    }

    func createCollectionFolder(named name: CollectionName, inFolder parentID: Int64?) throws -> CollectionFolder {
        try base.createCollectionFolder(named: name, inFolder: parentID)
    }

    func renameCollectionFolder(_ id: Int64, to name: CollectionName) throws {
        try base.renameCollectionFolder(id, to: name)
    }

    func moveCollectionFolder(_ id: Int64, toFolder parentID: Int64?) throws {
        try base.moveCollectionFolder(id, toFolder: parentID)
    }

    func deleteCollectionFolder(_ id: Int64, expecting contents: CollectionFolderContents) throws {
        try base.deleteCollectionFolder(id, expecting: contents)
    }

    func renameSmartCollection(_ id: Int64, to name: CollectionName) throws {
        try base.renameSmartCollection(id, to: name)
    }

    func setRules(_ rules: RuleTree, ofSmartCollection id: Int64) throws {
        try base.setRules(rules, ofSmartCollection: id)
    }

    func changeSmartCollection(
        _ id: Int64, to name: CollectionName, movingTo destination: CollectionDestination?, rules: RuleTree
    ) throws -> SmartCollection {
        try base.changeSmartCollection(id, to: name, movingTo: destination, rules: rules)
    }

    func deleteSmartCollection(_ id: Int64) throws {
        try base.deleteSmartCollection(id)
    }

    func saveFingerprint(_ fingerprint: ContentFingerprint, of item: MediaItem) throws -> Bool {
        if let failure = lock.withLock({ mediaFailure }) {
            throw failure
        }
        try countWrite()
        let isSaved = try base.saveFingerprint(fingerprint, of: item)
        let action = lock.withLock {
            if isSaved { fingerprintedIDs.append(item.id) }
            return afterFingerprint
        }
        action?()
        return isSaved
    }

    func endDueReads(of itemIDs: Set<Int64>) { base.endDueReads(of: itemIDs) }
}

final class CountingStore: CatalogStore, @unchecked Sendable {
    private let base: CatalogDatabase
    private let lock = NSLock()
    private var foldersCalls = 0
    private var beforeFolderLookup: (@Sendable () -> Void)?
    private var reads: [MatchingRead] = []
    private var afterMatchingRead: (@Sendable (MatchingRead) -> Void)?
    private var savedTimeFailure: CatalogError?
    private var beforeDueReadLookup: (@Sendable () -> Void)?
    private var leftToReadReads = 0
    private var beforeSharedSizesStep: (@Sendable () -> Void)?
    private var sharedSizesSteps: [[Int64]] = []

    /// Makes reading the time of the last scheduled rescan fail, or work again.
    func failSavedTime(_ error: CatalogError?) {
        lock.withLock { savedTimeFailure = error }
    }

    func lastScheduledRescanAt(volumeID: Int64) throws -> Int64? {
        if let error = lock.withLock({ savedTimeFailure }) {
            throw error
        }
        return try base.lastScheduledRescanAt(volumeID: volumeID)
    }

    /// Runs `action` before each question which files have to be read once more, while the
    /// indexer waits for the answer.
    func setBeforeDueReadLookup(_ action: (@Sendable () -> Void)?) {
        lock.withLock { beforeDueReadLookup = action }
    }

    func itemIDsWithDueRead(among itemIDs: [Int64]) throws -> Set<Int64> {
        lock.withLock { beforeDueReadLookup }?()
        return try base.itemIDsWithDueRead(among: itemIDs)
    }

    /// How often it was asked for the photos in some folders that have no fingerprint yet.
    var leftToReadCount: Int { lock.withLock { leftToReadReads } }

    func itemIDsWithoutFingerprint(inFolders folderIDs: [Int64]) throws -> [Int64] {
        lock.withLock { leftToReadReads += 1 }
        return try base.itemIDsWithoutFingerprint(inFolders: folderIDs)
    }

    func itemIDsWithoutFingerprint(fileSizes: [Int64]) throws -> [Int64] {
        try base.itemIDsWithoutFingerprint(fileSizes: fileSizes)
    }

    func fileSizes(
        among sizes: [Int64], ofAtMost limit: Int, withoutFingerprintInFolders folderIDs: [Int64]
    ) throws -> Set<Int64> {
        try base.fileSizes(among: sizes, ofAtMost: limit, withoutFingerprintInFolders: folderIDs)
    }

    func missingFileSizesToMatch(inFolders folderIDs: [Int64]) throws -> Set<Int64> {
        try base.missingFileSizesToMatch(inFolders: folderIDs)
    }

    /// Runs `action` before each step of the search for photos that share their size.
    func setBeforeSharedSizesStep(_ action: (@Sendable () -> Void)?) {
        lock.withLock { beforeSharedSizesStep = action }
    }

    func itemsOfSharedSizes(after last: SizePosition?, limit: Int) throws -> SharedSizesStep {
        lock.withLock { beforeSharedSizesStep }?()
        let step = try base.itemsOfSharedSizes(after: last, limit: limit)
        lock.withLock { sharedSizesSteps.append(Set(step.items.map(\.shape.fileSize)).sorted()) }
        return step
    }

    /// Returns the sizes that each step of that search found, and forgets them.
    func takeSharedSizesSteps() -> [[Int64]] {
        lock.withLock {
            defer { sharedSizesSteps = [] }
            return sharedSizesSteps
        }
    }

    /// One read of the catalog for matching moved files.
    enum MatchingRead: Equatable {
        case nextSize(Int64?)
        case items(count: Int)
    }

    var matchingReads: [MatchingRead] { lock.withLock { reads } }

    /// Runs `action` after every read for matching, while the indexer still waits for
    /// its result.
    func setAfterMatchingRead(_ action: (@Sendable (MatchingRead) -> Void)?) {
        lock.withLock { afterMatchingRead = action }
    }

    private func record(_ read: MatchingRead) {
        let action = lock.withLock {
            reads.append(read)
            return afterMatchingRead
        }
        action?(read)
    }

    private func recorded(_ items: [MediaItem]) -> [MediaItem] {
        record(.items(count: items.count))
        return items
    }

    /// Runs `action` at the start of every lookup of one folder.
    func setBeforeFolderLookup(_ action: @escaping @Sendable () -> Void) {
        lock.withLock { beforeFolderLookup = action }
    }

    init(base: CatalogDatabase) {
        self.base = base
    }

    var foldersCallCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return foldersCalls
    }

    func rootFolder() throws -> RootFolder? {
        try base.rootFolder()
    }

    func indexCoverage() throws -> IndexCoverage? {
        try base.indexCoverage()
    }

    func volume(matching identity: VolumeIdentity) throws -> Volume? {
        try base.volume(matching: identity)
    }

    func volume(id: Int64) throws -> Volume? {
        try base.volume(id: id)
    }

    func folder(id: Int64) throws -> Folder? {
        lock.withLock { beforeFolderLookup }?()
        return try base.folder(id: id)
    }

    func folders() throws -> [Folder] {
        lock.lock()
        foldersCalls += 1
        lock.unlock()
        return try base.folders()
    }

    func childFolders(parentID: Int64) throws -> [Folder] {
        try base.childFolders(parentID: parentID)
    }

    func folderIndexStateCounts() throws -> [IndexState: Int] {
        try base.folderIndexStateCounts()
    }

    func chosenFolderIndexStateCounts() throws -> [IndexState: Int] {
        try base.chosenFolderIndexStateCounts()
    }

    func mediaItems(inFolder folderID: Int64) throws -> [MediaItem] {
        try base.mediaItems(inFolder: folderID)
    }

    func activeIndexJob() throws -> IndexJob? {
        try base.activeIndexJob()
    }

    func mediaItems(fileSize: Int64, afterID: Int64, limit: Int) throws -> [MediaItem] {
        recorded(try base.mediaItems(fileSize: fileSize, afterID: afterID, limit: limit))
    }

    func presentItems(
        fileSize: Int64, fingerprints: [ContentFingerprint], afterID: Int64, limit: Int
    ) throws -> [MediaItem] {
        recorded(try base.presentItems(
            fileSize: fileSize, fingerprints: fingerprints, afterID: afterID, limit: limit
        ))
    }

    func nextFileSizeToMatch(after fileSize: Int64) throws -> Int64? {
        let next = try base.nextFileSizeToMatch(after: fileSize)
        record(.nextSize(next))
        return next
    }

    func itemsToMatch(fileSize: Int64, after last: MediaItem?, limit: Int) throws -> [MediaItem] {
        recorded(try base.itemsToMatch(fileSize: fileSize, after: last, limit: limit))
    }

    func countsOfItemsToMatch(_ fingerprints: [ContentFingerprint]) throws -> [ContentFingerprint: Int] {
        try base.countsOfItemsToMatch(fingerprints)
    }

    func countOfItemsToMatch(fileSize: Int64) throws -> Int {
        try base.countOfItemsToMatch(fileSize: fileSize)
    }
}

struct TestCatalog {
    let database: CatalogDatabase
    let root: RootFolder
    let writer: RecordingWriter
    let identity: VolumeIdentity
}

func makeCatalog(path: String = ":memory:") throws -> TestCatalog {
    let database = try CatalogDatabase(path: path)
    let identity = try #require(VolumeIdentity(networkServer: "test-nas.local", share: "TestShare"))
    let root = try database.addRootFolder(
        AddRootFolderCommand(
            volumeIdentity: identity,
            rootPath: try RelativePath(testRootPath)
        )
    )
    return TestCatalog(
        database: database,
        root: root,
        writer: RecordingWriter(base: database),
        identity: identity
    )
}

extension TestCatalog {
    /// The same catalog after quitting and opening chidori: only what it has saved is there.
    /// - Parameter path: The path of its file, or nil if it is in memory. Then its contents are
    ///   copied to a new one.
    func reopened(path: String? = nil) throws -> TestCatalog {
        let new: CatalogDatabase
        if let path {
            try database.dbQueue.close()
            new = try CatalogDatabase(path: path)
        } else {
            new = try CatalogDatabase(path: ":memory:")
            try database.dbQueue.backup(to: new.dbQueue)
        }
        return TestCatalog(database: new, root: root, writer: RecordingWriter(base: new), identity: identity)
    }
}

func queueEverything(_ catalog: TestCatalog) throws -> IndexJob {
    let scope = IndexScope.everything
    let plan = try scope.plan(rootID: catalog.root.id, folders: try catalog.database.folders())
    return try catalog.database.applyIndexScopePlan(plan, scope: scope)
}

func queueFolders(_ catalog: TestCatalog, _ folderIDs: [Int64]) throws -> IndexJob {
    let scope = try IndexScope.folders(folderIDs)
    let plan = try scope.plan(rootID: catalog.root.id, folders: try catalog.database.folders())
    return try catalog.database.applyIndexScopePlan(plan, scope: scope)
}

func makeIndexer(
    catalog: TestCatalog,
    fileSystem: any FileSystem,
    decoder: any ImageDecoder,
    mountResolver: (any VolumeMountResolver)? = nil,
    connection: (any VolumeConnection)? = nil,
    mountPath: String? = nil,
    batchSize: Int = 200,
    maxReads: Int = 1,
    contentHasher: any ContentHasher = NoopContentHasher(),
    clock: any CatalogClock = FixedClock(value: 5_000),
    reader: NASReader? = nil,
    slowFolderStore: any SlowFolderStore = EphemeralSlowFolderStore(),
    store: (any CatalogStore)? = nil,
    forgetPictures: @escaping @Sendable (MediaItem) async -> Void = { _ in }
) -> CatalogIndexer {
    let resolvedMountResolver: any VolumeMountResolver = mountResolver ?? TestMountResolver(
        paths: [catalog.identity.canonicalKey: mountPath ?? testMountPath]
    )
    return CatalogIndexer(
        store: store ?? catalog.database,
        writer: catalog.writer,
        fileSystem: fileSystem,
        decoder: decoder,
        connection: connection ?? FakeVolumeConnection(mountResolver: resolvedMountResolver),
        contentHasher: contentHasher,
        clock: clock,
        randomSeed: 7,
        batchSize: batchSize,
        reader: reader ?? NASReader(maxReads: maxReads),
        slowFolderStore: slowFolderStore,
        forgetPictures: forgetPictures
    )
}

struct NoopContentHasher: ContentHasher {
    func quickFingerprint(atPath path: String, size: Int64, modifiedAt: Int64) throws -> ContentFingerprint {
        throw ContentHashingError.notFound
    }
}

func jobStatus(_ database: CatalogDatabase, id: Int64) throws -> String? {
    try database.read { db in
        try String.fetchOne(db, sql: "SELECT status FROM index_jobs WHERE id = ?", arguments: [id])
    }
}

func absolute(_ relative: String) -> String {
    testMountPath + "/" + relative
}

func file(_ name: String, size: Int64 = 100, modified: Int64 = 1_000) -> FileEntry {
    FileEntry(name: name, kind: .regularFile, fileSize: size, modifiedAt: modified)
}

func directory(_ name: String) -> FileEntry {
    FileEntry(name: name, kind: .directory)
}

final class ConcurrencyProbeDecoder: ImageDecoder, @unchecked Sendable {
    private let lock = NSLock()
    private let delayForIndex: @Sendable (Int) -> TimeInterval
    private var active = 0
    private var peak = 0

    init(delayForIndex: @escaping @Sendable (Int) -> TimeInterval) {
        self.delayForIndex = delayForIndex
    }

    private func enter() -> Int {
        lock.lock()
        defer { lock.unlock() }
        active += 1
        peak = max(peak, active)
        return active
    }

    private func leave() {
        lock.lock()
        active -= 1
        lock.unlock()
    }

    private func index(of path: String) -> Int {
        Int((path as NSString).deletingPathExtension.suffix(2)) ?? 0
    }

    var maxActive: Int {
        lock.lock()
        defer { lock.unlock() }
        return peak
    }

    func photoMetadata(atPath path: String) throws -> PhotoMetadata {
        _ = enter()
        defer { leave() }
        let index = index(of: path)
        Thread.sleep(forTimeInterval: delayForIndex(index))
        return try PhotoMetadata(
            captureDate: Int64(index),
            width: 100 + index,
            height: 50,
            orientation: .up
        )
    }

    func videoMetadata(atPath path: String, cancellation: ReadCancellation) throws -> VideoMetadata {
        throw ImageDecodingError.unreadable
    }
}

struct FailingPathDecoder: ImageDecoder {
    func photoMetadata(atPath path: String) throws -> PhotoMetadata {
        if path.hasSuffix("zfail.jpg") {
            throw ImageDecodingError.toolUnavailable
        }
        return try PhotoMetadata(captureDate: 100, width: 100, height: 50, orientation: .up)
    }

    func videoMetadata(atPath path: String, cancellation: ReadCancellation) throws -> VideoMetadata {
        throw ImageDecodingError.unreadable
    }
}

