import Foundation
import ChidoriDomain

/// Loads the photos that Loupe view shows, one at a time, with the next and the
/// previous one ahead.
///
/// The view calls it whenever another photo is shown or its size changes, with
/// the items as the catalog has them now:
///
///     // The view's size in pixels, which is points times `backingScaleFactor`.
///     guard let box = PixelSize(width: …, height: …) else { return }
///     let photo = try await photos.show(item, fitting: box, next: next, previous: previous)
///     layer.contents = photo.makeCGImage()
///
/// - When only the photos before and after it change, call `loadAhead`. It never ends
///   the read of the photo shown, while canceling `show` and calling it again does.
/// - Until the photo arrives, show its thumbnail. For `LargePhotoError`, keep the
///   thumbnail and say why.
/// - Ignore `CancellationError`. Only the newest call returns something: a new one
///   ends all earlier ones with that error, also if they already have a photo.
/// - For every other zoom level, call `fullSize(of:)`, once for all of them. It counts as a new call too. `LargePhoto.fullSize`
///   already tells how large the photo will be.
/// - While the window is being resized, scale the photo you have and call `show`
///   once at the end, because another size means reading the file again.
/// - When the view closes, cancel the task that called and call `freeMemory()`.
///
/// Only one photo is read at a time, so that nothing slows down the one the user
/// waits for. Reads can block for a long time while the NAS is stalled, and
/// nothing can end them (decision 0016). The `reader` frees their place at once
/// when another photo is asked for, up to its limit of threads. It must not be
/// shared with indexing or anything else that could use up its places.
///
/// An `actor`, because calls overlap: while one waits for the NAS, the next one
/// must be able to replace it.
public actor LargePhotos {
    /// Names a decoded photo by its file's path, size and modification time, so
    /// a file that changed on the NAS is loaded again. The item tells two photos apart that
    /// have the same size and time and changed places.
    private struct Key: Hashable {
        let itemID: Int64
        let volumeID: Int64
        let path: String
        let fileSize: Int64
        let modifiedAt: Int64
        let size: LargePhotoSize

        func isSameFile(as other: Key) -> Bool {
            itemID == other.itemID && volumeID == other.volumeID && path == other.path
                && fileSize == other.fileSize && modifiedAt == other.modifiedAt
        }
    }

    private struct Wanted {
        let key: Key
        let item: MediaItem

        init(_ item: MediaItem, _ size: LargePhotoSize) {
            self.item = item
            key = Key(
                itemID: item.id,
                volumeID: item.volumeID,
                path: item.path.canonicalKey,
                fileSize: item.fileSize,
                modifiedAt: item.modifiedAt,
                size: size
            )
        }
    }

    private struct Load {
        let id: Int
        let key: Key
        let task: Task<LargePhoto, any Error>
    }

    private let store: any CatalogLookup
    private let connection: any VolumeConnection
    private let connectionChecker: ConnectionChecker
    private let loader: any LargePhotoLoader
    private let fileSystem: (any FileSystem)?
    private let reader: NASReader
    private let decodingThreads: NASReader
    private let userWaits: UserWaits?
    private let memoryLimit: Int

    /// How many calls there were. The number of a call tells whether it is still
    /// the newest.
    private(set) var callCount = 0
    /// What the newest call asked for.
    private var asked: Wanted?
    /// Counts while the newest call waits for its photo.
    private var newestWait: UserWaits.Wait?
    /// The photo in the view and those to load ahead, the most useful first.
    private var shown: Wanted?
    private var neighbors: [Wanted] = []
    /// The neighbors that haven't been tried yet.
    private var waitingAhead: [Wanted] = []
    private var running: Load?
    private var loadCount = 0
    private let replacedFiles = ReplacedFiles()
    /// The loads that read their file a second time, by ID, and how often it had been replaced when
    /// they began to.
    private var rereads: [Int: Int] = [:]
    /// Decoded photos, the most recently used last.
    private var cache: [(key: Key, photo: LargePhoto)] = []

    /// - Parameters:
    ///   - store: Looks up the volume of the photo.
    ///   - connectionCheckCatalog: Chooses the known file that the connection check reads.
    ///   - fileSystem: Tells whether a file is still the one that the catalog knows. Without it,
    ///     as in previews, that isn't checked.
    ///   - reader: Reads one photo at a time, for this service only.
    ///   - decodingThreads: Gives decoding threads of its own too. Decoding can't
    ///     be stopped, so a photo that isn't needed anymore may still be decoded
    ///     next to the new one, but never more than that.
    ///   - userWaits: Learns when the user waits for a photo.
    ///   - memoryLimit: How many bytes of decoded photos to keep. Decoding takes
    ///     more for a moment, measured as about three times the photo's own size,
    ///     for up to two photos at once. Three photos that
    ///     fill a 6K display and one with 48 megapixels need about 380 MB.
    ///   - randomSeed: Chooses the files that the connection check reads.
    public init(
        store: any CatalogLookup,
        connectionCheckCatalog: any ConnectionCheckCatalog,
        connection: any VolumeConnection,
        loader: any LargePhotoLoader,
        fileSystem: (any FileSystem)? = nil,
        reader: NASReader,
        decodingThreads: NASReader = NASReader(maxReads: 1, maxThreads: 2),
        userWaits: UserWaits? = nil,
        memoryLimit: Int = 512 << 20,
        randomSeed: UInt64
    ) {
        self.store = store
        self.connection = connection
        self.loader = loader
        self.fileSystem = fileSystem
        self.reader = reader
        self.decodingThreads = decodingThreads
        self.userWaits = userWaits
        self.memoryLimit = memoryLimit
        connectionChecker = ConnectionChecker(
            store: connectionCheckCatalog, connection: connection, randomSeed: randomSeed)
    }

    var isLoading: Bool { running != nil }
    var cachedBytes: Int { cache.reduce(0) { $0 + $1.photo.pixels.count } }

    /// Returns a photo as large as fits into `box`, then loads `next` and
    /// `previous` ahead. Whatever else was being loaded is dropped.
    ///
    /// Another photo may be in the file by now (`LargePhoto.source`). It is returned, because that is
    /// what the user would open, but not kept, so it is read again the next time.
    ///
    /// - Throws: `LargePhotoError`; `CancellationError` if the calling task was
    ///   canceled or a newer call replaced this one; or an error of the catalog.
    ///   A canceled call can end later if a newer one waits for the same photo.
    public func show(
        _ item: MediaItem,
        fitting box: PixelSize,
        next: MediaItem? = nil,
        previous: MediaItem? = nil
    ) async throws -> LargePhoto {
        // A canceled call may arrive after the one that replaced it.
        try Task.checkCancellation()
        let wanted = Wanted(item, .fit(box))
        shown = wanted
        neighbors = Self.wantedAhead([next, previous], fitting: box)
        return try await photo(wanted)
    }

    /// Replaces the neighbors given to `show`, without touching the photo shown: if that
    /// is still being loaded, the new neighbors come after it.
    ///
    /// Does nothing unless `item` is the photo shown, in this size. If `show` comes later,
    /// it brings its own neighbors, and after `freeMemory()` nothing is loaded ahead.
    public func loadAhead(
        next: MediaItem?, previous: MediaItem?, of item: MediaItem, fitting box: PixelSize
    ) {
        guard !Task.isCancelled, shown?.key == Wanted(item, .fit(box)).key else {
            return
        }
        let before = neighbors.map(\.key)
        let waiting = waitingAhead.map(\.key)
        neighbors = Self.wantedAhead([next, previous], fitting: box)
        // One that was tried already, perhaps without success, isn't tried again.
        waitingAhead = neighbors.filter { !before.contains($0.key) || waiting.contains($0.key) }
        stopRunning(unless: neighbors.map(\.key) + [asked?.key].compactMap { $0 })
        loadNext()
    }

    /// Returns a photo with all its pixels, and throws like `show`. The neighbors
    /// given to `show` stay in memory if they fit.
    public func fullSize(of item: MediaItem) async throws -> LargePhoto {
        try Task.checkCancellation()
        let full = Wanted(item, .full)
        // A photo smaller than the view was already decoded with all its pixels.
        let sufficient = cache.last { $0.key.isSameFile(as: full.key) && $0.photo.isFullSize }
        return try await photo(sufficient.map { Wanted(item, $0.key.size) } ?? full)
    }

    /// Forgets the decoded photos of an item, because another photo with the same path, size and time
    /// turned out to be in its file (`CatalogIndexer`, issue #513). Either the item is about to stand
    /// for that photo, or the photo gets an item of its own and this one goes missing. One that was
    /// asked for before and isn't loaded yet, whether it is being read or still waits for its turn,
    /// is shown but never kept (`run`).
    public func forget(_ item: MediaItem) {
        replacedFiles.note(item.id)
        cache.removeAll { $0.key.itemID == item.id }
    }

    /// Forgets all decoded photos, and stops loading ahead until the next call.
    /// A photo that a caller waits for still arrives.
    public func freeMemory() {
        cache.removeAll()
        stopLoadingAhead()
    }

    // MARK: - Choosing what to load

    private func photo(_ wanted: Wanted) async throws -> LargePhoto {
        callCount += 1
        let call = callCount
        // The call before goes on if its photo is now loaded ahead, but the user no longer waits
        // for that one.
        newestWait?.set(isWaiting: false)
        asked = wanted
        waitingAhead = neighbors
        if let reason = Self.reasonNotToLoad(wanted.item) {
            stopRunning(unless: neighbors.map(\.key))
            loadNext()
            throw reason
        }
        if let index = cache.firstIndex(where: { $0.key == wanted.key }) {
            let entry = cache.remove(at: index)
            cache.append(entry)
            stopRunning(unless: neighbors.map(\.key))
            loadNext()
            return entry.photo
        }
        // Even a neighbor has to make way. It is loaded again afterwards. So does a load of this very
        // photo that reads a second time, if the file was replaced once more since.
        let isOutdated = running.map { load in
            rereads[load.id].map { $0 != replacedFiles.count(of: load.key.itemID) } ?? false
        } ?? false
        stopRunning(unless: isOutdated ? [] : [wanted.key])
        // One that was loaded ahead counts from now on too.
        let wait = userWaits?.makeWait()
        wait?.set(isWaiting: true)
        newestWait = wait
        defer { wait?.set(isWaiting: false) }
        let load = running ?? start(wanted)
        let result = await withTaskCancellationHandler {
            await load.task.result
        } onCancel: {
            Task { await self.cancel(call) }
        }
        guard call == callCount, !Task.isCancelled else {
            throw CancellationError()
        }
        return try result.get()
    }

    private static func wantedAhead(_ items: [MediaItem?], fitting box: PixelSize) -> [Wanted] {
        items.compactMap { $0 }
            .filter { reasonNotToLoad($0) == nil }
            .map { Wanted($0, .fit(box)) }
    }

    /// Why an item has no large photo, without looking at its file.
    private static func reasonNotToLoad(_ item: MediaItem) -> LargePhotoError? {
        switch item.kind {
        case .photo: item.isMissing ? .missing : nil
        case .video: item.isMissing ? .missing : .showThumbnail
        case .unsupported: .unsupported
        }
    }

    private func cancel(_ call: Int) {
        guard call == callCount else {
            return
        }
        asked = nil
        stopLoadingAhead()
    }

    private func stopLoadingAhead() {
        // So that `loadAhead` doesn't start it again before the next `show`.
        shown = nil
        neighbors = []
        waitingAhead = []
        stopRunning(unless: [asked?.key].compactMap { $0 })
    }

    private func stopRunning(unless keys: [Key]) {
        guard let running, !keys.contains(running.key) else {
            return
        }
        running.task.cancel()
        self.running = nil
    }

    private func start(_ wanted: Wanted) -> Load {
        loadCount += 1
        let id = loadCount
        // Noted now, not when the read gets its turn, as for a thumbnail (`ThumbnailService`).
        let replacementsAtStart = replacedFiles.count(of: wanted.item.id)
        let task = Task { try await run(wanted, id: id, replacementsAtStart: replacementsAtStart) }
        let load = Load(id: id, key: wanted.key, task: task)
        running = load
        return load
    }

    /// Starts the next photo to load ahead, if nothing else is being loaded.
    private func loadNext() {
        while running == nil, !waitingAhead.isEmpty {
            let wanted = waitingAhead.removeFirst()
            if !cache.contains(where: { $0.key == wanted.key }) {
                _ = start(wanted)
            }
        }
    }

    // MARK: - Loading one photo

    private func run(_ wanted: Wanted, id: Int, replacementsAtStart: Int) async throws -> LargePhoto {
        let itemID = wanted.item.id
        let result: Result<LargePhoto, any Error>
        do {
            var read = try await load(wanted)
            // Another photo took the file's place since this read began (`forget`), so it may show the
            // earlier one. Once more, and no further: files that change all the time would keep it going
            // for ever. The task of a load that was dropped is canceled, so it reads nothing.
            if read.replacements != replacedFiles.count(of: itemID) {
                rereads[id] = replacedFiles.count(of: itemID)
                read = try await load(wanted)
            }
            result = .success(read.photo)
        } catch {
            result = .failure(error)
        }
        rereads[id] = nil
        // Another photo may have taken this one's place meanwhile.
        guard running?.id == id else {
            throw CancellationError()
        }
        running = nil
        switch result {
        case .success(let photo):
            // If the file was replaced since the load began, the photo is only shown, as for a
            // thumbnail (`ThumbnailService`). No `await` between this and keeping it.
            if photo.source == .knownFile, replacedFiles.count(of: itemID) == replacementsAtStart {
                keep(photo, for: wanted.key)
            }
        case .failure(LargePhotoError.disconnected), .failure(LargePhotoError.tooSlow):
            // The others would only block more threads.
            waitingAhead = []
        case .failure:
            break
        }
        loadNext()
        return try result.get()
    }

    /// - Returns: Also how often the file had been replaced when reading it began (`ReplacedFiles`).
    private func load(_ wanted: Wanted) async throws -> (photo: LargePhoto, replacements: Int) {
        guard let volume = try store.volume(id: wanted.item.volumeID) else {
            throw CatalogError.invalidStoredData
        }
        let mount = try await currentMount(of: volume)
        let file: Data
        let source: PictureSource
        let replacements: Int
        do {
            (file, source, replacements) = try await readFile(
                of: wanted.item, onVolumeAt: mount.path
            )
        } catch {
            throw await reason(for: error, loading: wanted, from: volume, mount: mount)
        }
        do {
            let photo = try await decodingThreads.read { [loader] in
                var photo = try loader.decode(file, at: wanted.key.size)
                photo.source = source
                return photo
            }
            return (photo, replacements)
        } catch NASReadError.timedOut {
            throw LargePhotoError.damaged
        }
    }

    private func currentMount(of volume: Volume) async throws -> VolumeMount {
        do {
            let mount = try await reader.read { [connection] in connection.currentMount(of: volume) }
            guard let mount, VolumeMountPath.isUsable(mount.path) else {
                throw LargePhotoError.disconnected
            }
            return mount
        } catch NASReadError.timedOut {
            throw LargePhotoError.disconnected
        }
    }

    private func readFile(
        of item: MediaItem, onVolumeAt mountPath: String
    ) async throws -> (Data, PictureSource, Int) {
        let path = VolumeMountPath.absolutePath(mountPath: mountPath, relative: item.path)
        let known = PictureSource.SeenFile(size: item.fileSize, modifiedAt: item.modifiedAt)
        // `reader` stops waiting for a read, but can't end it. This does, at the
        // next part of the file, however this function ends.
        let cancellation = ReadCancellation()
        defer { cancellation.cancel() }
        return try await reader.read { [loader, fileSystem, replacedFiles] in
            // Only now, as this may have waited for its turn.
            let replacements = replacedFiles.count(of: item.id)
            let (file, source) = try PictureSource.reading(known) {
                try loader.readFile(atPath: path) { cancellation.isCanceled }
            } lookUp: {
                (try? PictureSource.of(path, onVolumeAt: mountPath, known: known, in: fileSystem)) ?? .unclear
            }
            return (file, source, replacements)
        }
    }

    /// Finds out whether a failed read was the file's fault or an outage. Nobody
    /// sees the errors of photos loaded ahead, so those skip the check.
    private func reason(
        for error: any Error,
        loading wanted: Wanted,
        from volume: Volume,
        mount: VolumeMount
    ) async -> any Error {
        let reason: LargePhotoError
        switch error {
        case NASReadError.timedOut: reason = .tooSlow
        case LargePhotoError.missing: reason = .missing
        case LargePhotoError.unreadable: reason = .unreadable
        default: return error
        }
        guard asked?.key == wanted.key else {
            return reason
        }
        do {
            // The photo's folder may have been renamed, so no other file in it is tried.
            let check = ConnectionCheck(mount: mount, search: .init(notDirectlyIn: wanted.item.folderID))
            let verdict = try await connectionChecker.run(check, on: volume, using: reader)
            return verdict == .disconnected ? LargePhotoError.disconnected : reason
        } catch is CancellationError {
            return CancellationError()
        } catch {
            return LargePhotoError.disconnected
        }
    }

    // MARK: - Memory

    /// Keeps a photo, and drops the least useful ones until the limit is kept. That
    /// can be the new photo itself, so loading ahead never displaces the photo
    /// that is shown.
    private func keep(_ photo: LargePhoto, for key: Key) {
        cache.append((key, photo))
        while cachedBytes > memoryLimit {
            var least = 0
            // `>` keeps the first of equal ones, which wasn't used for longest.
            for index in cache.indices
            where uselessness(of: cache[index].key) > uselessness(of: cache[least].key) {
                least = index
            }
            cache.remove(at: least)
        }
    }

    /// 0 for the most useful photo. All that aren't wanted now are equal.
    private func uselessness(of key: Key) -> Int {
        let useful = [asked, shown].compactMap { $0 } + neighbors
        return useful.firstIndex { $0.key == key } ?? useful.count
    }
}
