import CoreGraphics
import Darwin
import Foundation
import ImageIO
import UniformTypeIdentifiers
import ChidoriDomain
import ChidoriFileSystem
import ChidoriImaging
import ChidoriPersistence
import ChidoriServices

// Index read benchmark (issue #130): where does indexing spend its time, and
// which way of reading photo metadata is fastest?
//
// Defaults to synthetic local JPEGs. Set CHIDORI_INDEX_FOLDERS to a text file
// with one "photo count<TAB>absolute folder path" per line to sample a real
// library. The benchmark only lists folders and reads photos. It writes to a
// temporary catalog under made-up names, and prints only totals and timings,
// never a path or name.
//
// Reading a file twice is much faster the second time, so no photo is read by
// two settings. Instead, each folder's photos are split between the settings,
// or whole small folders of similar size are dealt out to them. The settings
// run in several rounds in a changing order, so a slow spell on the NAS
// doesn't hit only one of them.

struct BenchError: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}

/// One way of reading the metadata of a folder's photos.
enum Setting: String, CaseIterable, Sendable {
    /// What `CatalogIndexer` did before #106: start 8 reads, wait for all of them.
    case groupsOf8 = "groups of 8"
    /// Always 8 reads in progress: a finished one starts the next.
    case window8 = "8 at once"
    /// What `CatalogIndexer` does.
    case window16 = "16 at once (indexing)"
    /// 8 at once, but fetching the start of the file in one read instead of
    /// letting ImageIO decide what to read.
    case header8 = "8 at once, one read each"

    var limit: Int { self == .window16 ? 16 : 8 }
}

struct Options {
    let foldersFile: String?
    let photosPerSetting: Int
    let rounds: Int
    let seed: UInt64

    static func fromEnvironment() -> Options {
        let environment = ProcessInfo.processInfo.environment
        func number(_ name: String) -> Int? {
            environment[name].flatMap(Int.init).flatMap { $0 > 0 ? $0 : nil }
        }
        let folders = environment["CHIDORI_INDEX_FOLDERS"].flatMap { $0.isEmpty ? nil : $0 }
        return Options(
            foldersFile: folders,
            photosPerSetting: number("CHIDORI_INDEX_PHOTOS") ?? (folders == nil ? 200 : 10_000),
            rounds: number("CHIDORI_INDEX_ROUNDS") ?? 4,
            seed: UInt64(number("CHIDORI_INDEX_SEED") ?? 130)
        )
    }
}

struct SourceFolder: Sendable {
    let path: String
    let photoCount: Int
}

/// Part of one folder, read by one setting.
struct Block: Sendable {
    let photoPaths: [String]
}

/// Totals for one setting over all rounds.
struct Totals {
    var photos = 0
    var failures = 0
    var fallbacks = 0
    var readWall = 0.0
    var slotSeconds = 0.0
    var databaseWall = 0.0
    var receivedBytes: UInt64 = 0
    var latencies: [Double] = []
    var roundRates: [Double] = []
}

/// Time spent listing folders of one size class.
struct Listing {
    var folders = 0
    var entries = 0
    var wall = 0.0

    var perFolder: Double { wall / Double(max(folders, 1)) }

    mutating func add(entries count: Int, wall seconds: Double) {
        folders += 1
        entries += count
        wall += seconds
    }
}

struct ReadOutcome: Sendable {
    let metadata: PhotoMetadata?
    let seconds: Double
    let usedFallback: Bool
}

func seconds(_ duration: Duration) -> Double {
    let parts = duration.components
    return Double(parts.seconds) + Double(parts.attoseconds) / 1e18
}

/// Bytes received on all network interfaces. Other traffic on the Mac counts
/// too, so a difference between two values is an upper limit.
///
/// macOS keeps these counters in 32 bits, so they start again at 0 after
/// 4 GB. `&+` and `&-` are Swift's operators that wrap around the same way
/// instead of crashing, which keeps differences below 4 GB correct.
func receivedNetworkBytes() -> UInt32 {
    var list: UnsafeMutablePointer<ifaddrs>?
    guard getifaddrs(&list) == 0 else { return 0 }
    defer { freeifaddrs(list) }
    var total: UInt32 = 0
    var next = list
    while let entry = next {
        next = entry.pointee.ifa_next
        guard let address = entry.pointee.ifa_addr,
              address.pointee.sa_family == UInt8(AF_LINK),
              String(cString: entry.pointee.ifa_name).hasPrefix("en"),
              let data = entry.pointee.ifa_data else { continue }
        total = total &+ data.assumingMemoryBound(to: if_data.self).pointee.ifi_ibytes
    }
    return total
}

/// Reads the start of a file once and lets ImageIO parse only those bytes.
enum HeaderReader {
    static let byteCount = 128 * 1024

    /// Nil when the start of the file isn't enough or can't be read.
    static func metadata(atPath path: String) -> PhotoMetadata? {
        let descriptor = open(path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard descriptor >= 0 else { return nil }
        defer { close(descriptor) }
        var bytes = [UInt8](repeating: 0, count: byteCount)
        let count = read(descriptor, &bytes, byteCount)
        guard count > 0 else { return nil }
        let source = CGImageSourceCreateIncremental(
            [kCGImageSourceShouldCache: false] as CFDictionary
        )
        CGImageSourceUpdateData(source, Data(bytes[0..<count]) as CFData, count < byteCount)
        guard let raw = CGImageSourceCopyPropertiesAtIndex(source, 0, nil),
              let properties = raw as? [CFString: Any],
              let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
              let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue else {
            return nil
        }
        // The capture date isn't parsed here. That is CPU work on bytes that
        // are already in memory, so it doesn't change how long reading takes.
        return try? PhotoMetadata(
            captureDate: nil,
            width: width,
            height: height,
            orientation: (properties[kCGImagePropertyOrientation] as? NSNumber)
                .flatMap { PhotoOrientation(rawValue: $0.intValue) }
        )
    }
}

/// Reads through the indexer's `NASReader`, so its threads are measured too.
let reader = NASReader()

func readPhoto(_ path: String, setting: Setting, decoder: ChidoriImageDecoder) async -> ReadOutcome {
    let start = ContinuousClock.now
    if setting == .header8,
       let metadata = try? await reader.read({ HeaderReader.metadata(atPath: path) }) {
        return ReadOutcome(
            metadata: metadata,
            seconds: seconds(ContinuousClock.now - start),
            usedFallback: false
        )
    }
    let metadata = try? await reader.read { try decoder.photoMetadata(atPath: path) }
    return ReadOutcome(
        metadata: metadata,
        seconds: seconds(ContinuousClock.now - start),
        usedFallback: setting == .header8
    )
}

/// Reads one block and returns the outcomes in the order of its photos.
func readBlock(_ block: Block, setting: Setting, decoder: ChidoriImageDecoder) async -> [ReadOutcome] {
    var outcomes = [ReadOutcome?](repeating: nil, count: block.photoPaths.count)
    let paths = block.photoPaths
    if setting == .groupsOf8 {
        var start = 0
        while start < paths.count {
            let end = min(start + setting.limit, paths.count)
            await withTaskGroup(of: (Int, ReadOutcome).self) { group in
                for index in start..<end {
                    group.addTask {
                        (index, await readPhoto(paths[index], setting: setting, decoder: decoder))
                    }
                }
                for await (index, outcome) in group { outcomes[index] = outcome }
            }
            start = end
        }
    } else {
        await withTaskGroup(of: (Int, ReadOutcome).self) { group in
            var next = 0
            func startNext() {
                guard next < paths.count else { return }
                let index = next
                next += 1
                group.addTask {
                    (index, await readPhoto(paths[index], setting: setting, decoder: decoder))
                }
            }
            for _ in 0..<setting.limit { startNext() }
            for await (index, outcome) in group {
                outcomes[index] = outcome
                startNext()
            }
        }
    }
    return outcomes.compactMap { $0 }
}

/// A temporary catalog that receives the results under made-up names, to time
/// the database part of indexing.
final class ScratchCatalog {
    private let database: CatalogDatabase
    private let root: RootFolder
    private var folderCount = 0
    private var random: SplitMix64

    init(directory: URL, seed: UInt64) throws {
        database = try CatalogDatabase(path: directory.appendingPathComponent("catalog.sqlite").path)
        guard let identity = VolumeIdentity(networkServer: "bench.invalid", share: "bench") else {
            throw BenchError("could not create the scratch volume")
        }
        root = try database.addRootFolder(
            AddRootFolderCommand(volumeIdentity: identity, rootPath: try RelativePath("Bench"))
        )
        random = SplitMix64(seed: seed)
    }

    func store(_ outcomes: [ReadOutcome]) throws {
        folderCount += 1
        let path = "Bench/folder-\(folderCount)"
        let folder = try database.upsertFolder(
            volumeID: root.volumeID,
            parentID: root.id,
            path: try RelativePath(path),
            indexState: .indexing
        )
        _ = try database.mediaItems(inFolder: folder.id)
        var drafts: [MediaItemDraft] = []
        for (index, outcome) in outcomes.enumerated() {
            drafts.append(try MediaItemDraft(
                volumeID: root.volumeID,
                folderID: folder.id,
                kind: outcome.metadata == nil ? .unsupported : .photo,
                path: try RelativePath("\(path)/item-\(index).jpg"),
                randomKey: random.nextRandomKey(),
                metadata: outcome.metadata.map { .photo($0) } ?? .unsupported,
                fileSize: 1,
                modifiedAt: 1,
                dateAdded: 1
            ))
            if drafts.count == 200 {
                try database.upsertMediaItems(drafts)
                drafts.removeAll(keepingCapacity: true)
            }
        }
        if !drafts.isEmpty { try database.upsertMediaItems(drafts) }
    }
}

// MARK: - Sampling

/// Folders with at least this many photos are sampled separately, because a
/// few of them can hold a large part of a library.
let largeFolderSize = 2_000
/// Photos read from one large folder, over all settings.
let largeFolderShare = 1_000
/// Smaller folders than this are given to one setting whole. Splitting them
/// would make every part end with idle readers.
let splitSize = 64

/// Picks random folders until they hold `photos` photos, with large and other
/// folders in the same proportion as in the library.
func sampleFolders(
    _ folders: [SourceFolder],
    photos: Int,
    using random: inout SplitMix64
) -> [SourceFolder] {
    func pick(_ candidates: [SourceFolder], photos: Int, perFolder: Int) -> [SourceFolder] {
        // Sorting by a random key shuffles with the seeded generator, so the
        // same seed always picks the same folders.
        let shuffled = candidates.map { ($0, random.next()) }.sorted { $0.1 < $1.1 }.map(\.0)
        var picked: [SourceFolder] = []
        var total = 0
        for folder in shuffled where total < photos {
            picked.append(folder)
            total += min(folder.photoCount, perFolder)
        }
        return picked
    }
    let usable = folders.filter { $0.photoCount > 0 }
    let large = usable.filter { $0.photoCount >= largeFolderSize }
    let other = usable.filter { $0.photoCount < largeFolderSize }
    let total = usable.reduce(0) { $0 + $1.photoCount }
    guard total > 0 else { return [] }
    let largePhotos = photos * large.reduce(0) { $0 + $1.photoCount } / total
    return pick(large, photos: largePhotos, perFolder: largeFolderShare)
        + pick(other, photos: photos - largePhotos, perFolder: .max)
}

/// Splits the listed photos between the settings. Neighboring photos stay
/// together, as in real indexing, because they are often close on the disk.
func assignBlocks(_ folders: [[String]], round: Int) -> [Setting: [Block]] {
    let settings = Setting.allCases
    var result: [Setting: [Block]] = [:]
    var turn = round
    // Whole small folders are dealt out in order of size, so each setting
    // gets folders of about the same size.
    for photos in folders.sorted(by: { $0.count < $1.count }) where !photos.isEmpty {
        if photos.count < splitSize {
            result[settings[turn % settings.count], default: []].append(Block(photoPaths: photos))
        } else {
            let part = photos.count / settings.count
            for index in settings.indices {
                let start = index * part
                let end = index == settings.count - 1 ? photos.count : start + part
                result[settings[(turn + index) % settings.count], default: []]
                    .append(Block(photoPaths: Array(photos[start..<end])))
            }
        }
        turn += 1
    }
    return result
}

// MARK: - Sources

func loadFolders(from file: String) throws -> [SourceFolder] {
    guard let text = try? String(contentsOfFile: file, encoding: .utf8) else {
        throw BenchError("could not read the folder list")
    }
    return try text.split(separator: "\n").map { line in
        let parts = line.split(separator: "\t", maxSplits: 1)
        guard parts.count == 2, let count = Int(parts[0]), count >= 0, parts[1].hasPrefix("/") else {
            throw BenchError("the folder list has an invalid line")
        }
        return SourceFolder(path: String(parts[1]), photoCount: count)
    }
}

func writeSyntheticFolders(in directory: URL, photos: Int) throws -> [SourceFolder] {
    guard let context = CGContext(
        data: nil, width: 1600, height: 1200, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else {
        throw BenchError("could not create a synthetic image")
    }
    for step in 0..<400 {
        context.setFillColor(CGColor(red: Double(step % 7) / 7, green: Double(step % 11) / 11, blue: 0.5, alpha: 1))
        context.fill(CGRect(x: step * 37 % 1600, y: step * 53 % 1200, width: 90, height: 70))
    }
    let data = NSMutableData()
    guard let image = context.makeImage(),
          let destination = CGImageDestinationCreateWithData(
              data, UTType.jpeg.identifier as CFString, 1, nil
          ) else {
        throw BenchError("could not create a synthetic image")
    }
    let properties = [kCGImagePropertyOrientation: 6] as CFDictionary
    CGImageDestinationAddImage(destination, image, properties)
    guard CGImageDestinationFinalize(destination) else {
        throw BenchError("could not create a synthetic image")
    }
    var folders: [SourceFolder] = []
    var written = 0
    let sizes = [12, 40, 90, 200]
    while written < photos {
        let count = sizes[folders.count % sizes.count]
        let folder = directory.appendingPathComponent("folder-\(folders.count)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for index in 0..<count {
            try (data as Data).write(to: folder.appendingPathComponent("item-\(index).jpg"))
        }
        folders.append(SourceFolder(path: folder.path, photoCount: count))
        written += count
    }
    return folders
}

// MARK: - Run

@main
struct IndexReadBench {
    static func main() async {
        setvbuf(stdout, nil, _IOLBF, 0)
        do {
            try await run()
        } catch let error as BenchError {
            print("error: \(error)")
            exit(1)
        } catch {
            // Other errors can contain a path, so only their type is shown.
            print("error: \(type(of: error))")
            exit(1)
        }
    }

    static func run() async throws {
        let options = Options.fromEnvironment()
        let scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("chidori-index-bench-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }

        let settings = Setting.allCases
        let wanted = options.photosPerSetting * settings.count
        let library = try options.foldersFile.map(loadFolders)
            ?? writeSyntheticFolders(in: scratch.appendingPathComponent("photos"), photos: wanted * 2)
        var random = SplitMix64(seed: options.seed)
        let sample = sampleFolders(library, photos: wanted, using: &random)
        guard !sample.isEmpty else { throw BenchError("the folder list has no photos") }
        let catalog = try ScratchCatalog(directory: scratch, seed: options.seed)
        let decoder = ChidoriImageDecoder()
        let fileSystem = LocalFileSystem()

        print("source: \(options.foldersFile == nil ? "synthetic" : "library sample"), "
            + "\(sample.count) folders, \(options.rounds) rounds")
        var totals = Dictionary(uniqueKeysWithValues: settings.map { ($0, Totals()) })
        var largeListing = Listing()
        var otherListing = Listing()
        var listingFailures = 0
        var headerPaths: [String] = []

        for round in 0..<options.rounds {
            var listed: [[String]] = []
            let roundFolders = sample.enumerated()
                .filter { $0.offset % options.rounds == round }.map(\.element)
            print("\(Int(Date().timeIntervalSince1970)) round \(round + 1): listing")
            for folder in roundFolders {
                let start = ContinuousClock.now
                let entries: [FileEntry]
                do {
                    entries = try fileSystem.listDirectory(atPath: folder.path)
                } catch {
                    listingFailures += 1
                    if listingFailures >= 3 { throw BenchError("three folders couldn't be listed") }
                    continue
                }
                let wall = seconds(ContinuousClock.now - start)
                if folder.photoCount >= largeFolderSize {
                    largeListing.add(entries: entries.count, wall: wall)
                } else {
                    otherListing.add(entries: entries.count, wall: wall)
                }
                var photos = entries.filter {
                    $0.kind == .regularFile && !EntryClassifier.isJunk(name: $0.name)
                        && EntryClassifier.mediaKind(forFileName: $0.name) == .photo
                }.map { folder.path + "/" + $0.name }
                if photos.count >= largeFolderSize {
                    let start = Int(random.next() % UInt64(photos.count - largeFolderShare))
                    photos = Array(photos[start..<(start + largeFolderShare)])
                }
                listed.append(photos)
            }
            let blocks = assignBlocks(listed, round: round)
            let order = settings.indices.map { settings[($0 + round) % settings.count] }
            for setting in order {
                guard let work = blocks[setting] else { continue }
                print("\(Int(Date().timeIntervalSince1970)) round \(round + 1): \(setting.rawValue)")
                var total = totals[setting] ?? Totals()
                var roundPhotos = 0
                var roundWall = 0.0
                var failuresInARow = 0
                let bytesBefore = receivedNetworkBytes()
                for block in work {
                    let start = ContinuousClock.now
                    let outcomes = await readBlock(block, setting: setting, decoder: decoder)
                    let wall = seconds(ContinuousClock.now - start)
                    roundWall += wall
                    roundPhotos += outcomes.count
                    total.slotSeconds += wall * Double(setting.limit)
                    for outcome in outcomes {
                        total.latencies.append(outcome.seconds)
                        if outcome.usedFallback { total.fallbacks += 1 }
                        failuresInARow = outcome.metadata == nil ? failuresInARow + 1 : 0
                        if outcome.metadata == nil { total.failures += 1 }
                        if failuresInARow >= 25 {
                            throw BenchError("25 photos in a row couldn't be read")
                        }
                    }
                    let databaseStart = ContinuousClock.now
                    try catalog.store(outcomes)
                    total.databaseWall += seconds(ContinuousClock.now - databaseStart)
                    if setting == .header8, headerPaths.count < 200 {
                        headerPaths += block.photoPaths.prefix(200 - headerPaths.count)
                    }
                }
                total.receivedBytes += UInt64(receivedNetworkBytes() &- bytesBefore)
                total.photos += roundPhotos
                total.readWall += roundWall
                if roundWall > 0 { total.roundRates.append(Double(roundPhotos) / roundWall) }
                totals[setting] = total
            }
        }
        print("\(Int(Date().timeIntervalSince1970)) done")

        var matching = 0
        var compared = 0
        for path in headerPaths {
            guard let header = HeaderReader.metadata(atPath: path),
                  let full = try? decoder.photoMetadata(atPath: path) else { continue }
            compared += 1
            if header.width == full.width, header.height == full.height,
               header.orientation == full.orientation { matching += 1 }
        }
        report(totals, library: library, large: largeListing, other: otherListing, options: options)
        print("size and orientation from one read match ImageIO: \(matching) of \(compared)")
    }

    static func report(
        _ totals: [Setting: Totals],
        library: [SourceFolder],
        large: Listing,
        other: Listing,
        options: Options
    ) {
        func f(_ value: Double, _ digits: Int = 1) -> String { String(format: "%.\(digits)f", value) }
        // Small folders take much longer to list per photo than large ones,
        // so each size counts as often as it occurs in the whole library.
        let largeFolders = library.filter { $0.photoCount >= largeFolderSize }.count
        let libraryPhotos = library.reduce(0) { $0 + $1.photoCount }
        let listingHours = (large.perFolder * Double(largeFolders)
            + other.perFolder * Double(library.count - largeFolders)) / 3600
        print("\nlisting: \(f(large.perFolder, 1)) s per large folder (\(large.folders) listed), "
            + "\(f(other.perFolder * 1000, 0)) ms per other folder (\(other.folders) listed), "
            + "\(f(listingHours)) h for all folders with photos\n")
        print("| Setting | Photos | Photos/s, reads only | Slowest-fastest round | Read, median / 95% | "
            + "Readers busy | Received per photo | Database per photo | Unreadable | All photos and folders |")
        print("|---|---|---|---|---|---|---|---|---|---|")
        for setting in Setting.allCases {
            guard let total = totals[setting], total.photos > 0 else { continue }
            let photos = Double(total.photos)
            let sorted = total.latencies.sorted()
            func percentile(_ p: Double) -> Double { sorted[Int(Double(sorted.count - 1) * p)] * 1000 }
            let busy = total.latencies.reduce(0, +) / total.slotSeconds * 100
            let perPhoto = (total.readWall + total.databaseWall) / photos
            print("| \(setting.rawValue) | \(total.photos) | \(f(photos / total.readWall)) | "
                + "\(f(total.roundRates.min() ?? 0))-\(f(total.roundRates.max() ?? 0)) | "
                + "\(f(percentile(0.5))) / \(f(percentile(0.95))) ms | \(f(busy, 0))% | "
                + "\(f(Double(total.receivedBytes) / photos / 1024, 0)) KB | "
                + "\(f(total.databaseWall / photos * 1000, 3)) ms | \(total.failures) | "
                + "\(f(perPhoto * Double(libraryPhotos) / 3600 + listingHours)) h |")
            if total.fallbacks > 0 {
                print("  (\(total.fallbacks) photos needed ImageIO after the single read)")
            }
        }
        print("")
    }
}
