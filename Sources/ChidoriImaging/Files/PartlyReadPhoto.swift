import Darwin
import Foundation
import ImageIO
import ChidoriServices

/// A photo of which only those parts are read that ImageIO looks at.
///
/// ImageIO can't say which bytes it needs: it wants all of them, or the file's path. With the
/// path, it maps the file into memory, which the NAS notes in the file's status time (system
/// invariant S1). So this class does what macOS would do, but with plain reads:
///
/// 1. It reserves memory as large as the file. That costs nothing: macOS hands out a page of
///    memory, full of zeros, only when somebody uses it.
/// 2. It reads the first part of the file into it, which is all that most photos need, and
///    lets ImageIO work with that memory as if it were the whole file.
/// 3. Then it asks macOS which pages are in use. If ImageIO only looked at pages that were read,
///    its answer is the one for the whole file. Otherwise it saw zeros: this reads those pages,
///    and some behind them, and asks ImageIO again.
///
/// So the result is always the same as for the whole file, for each format, without knowing how
/// it is built. Numbers are in docs/benchmarks/original-reads.md.
final class PartlyReadPhoto {
    /// Indexing reads this much of each photo at once (docs/benchmarks/index-reads.md).
    static let firstPart = 128 << 10
    /// ImageIO opens no larger file, by its path either. So no photo that it can show is refused
    /// for its size, and the few huge ones take as much memory as ImageIO needs of them.
    static let maxFileSize = Int(Int32.max)
    /// When the Mac is short of memory, macOS may take pages back, and those that ImageIO only
    /// read would then look as if nobody had used them. That was never seen, and all missed pages
    /// would have to go within one look. The longer a look takes, the likelier it is, so no
    /// answer that took longer than this counts, unless all of the file is there.
    static let longestLook = Duration.seconds(2)

    enum Failure: Error {
        /// The file is larger than the limit.
        case tooLarge
        /// macOS reserves no memory for a file without content.
        case empty
        case noMemory
    }

    private let file: OriginalFile
    private let memory: ReservedMemory
    private let maxBytesRead: Int
    private let longestLook: Duration
    private let isCanceled: () -> Bool
    /// For each page, whether it has what the file has there.
    private var isRead: [Bool]
    /// How much is read behind each page that ImageIO missed. It grows, so that a photo that is
    /// needed completely doesn't take many rounds.
    private var readAhead = firstPart
    private(set) var bytesRead = 0

    var isComplete: Bool { bytesRead == file.size }
    var fileSize: Int { file.size }
    /// Which file this is. What `look` returned is of this one, because it makes sure that nobody wrote to it.
    var seenFile: PictureSource.SeenFile? { file.seenFile }

    /// Opens the file and reads its first part.
    ///
    /// Only tests set another limit or another time.
    init(
        path: String, maxBytesRead: Int = PartlyReadPhoto.maxFileSize,
        longestLook: Duration = PartlyReadPhoto.longestLook, isCanceled: @escaping () -> Bool = { false }
    ) throws {
        guard !isCanceled() else {
            throw CancellationError()
        }
        file = try OriginalFile(path: path)
        guard file.size <= Self.maxFileSize else {
            throw Failure.tooLarge
        }
        guard file.size > 0 else {
            throw Failure.empty
        }
        guard let memory = ReservedMemory(byteCount: file.size) else {
            throw Failure.noMemory
        }
        self.memory = memory
        self.maxBytesRead = maxBytesRead
        self.longestLook = longestLook
        self.isCanceled = isCanceled
        isRead = Array(repeating: false, count: memory.pageCount)
        try read(pages: 0..<min(isRead.count, Self.firstPart / ReservedMemory.pageSize))
    }

    /// Reads the rest of the file, if it isn't too large.
    func readAll() throws {
        for pages in missing(where: { _ in true }) {
            try read(pages: pages)
        }
    }

    /// Calls `body` with the photo, again and again until it only saw what the file really has.
    ///
    /// `body` must decode what it returns: a picture that decodes later would see zeros. If
    /// ImageIO can't read the file, `body` says so in its result instead of throwing an error,
    /// because that can also be due to a part that isn't there yet.
    ///
    /// - Parameter size: If the first part isn't enough, a file up to this size is read completely.
    func look<Result>(readingAllUpTo size: Int = 0, _ body: (CGImageSource?) -> Result) throws -> Result {
        while true {
            guard !isCanceled() else {
                throw CancellationError()
            }
            let start = ContinuousClock.now
            // Frees at once what ImageIO made for this round.
            let result = autoreleasepool {
                body(CGImageSourceCreateWithData(
                    memory.data(count: file.size) as CFData, [kCGImageSourceShouldCache: false] as CFDictionary))
            }
            if !isComplete {
                // Without an answer from macOS, nobody knows what ImageIO saw.
                guard ContinuousClock.now - start <= longestLook, let used = memory.usedPages() else {
                    try readAll()
                    continue
                }
                let missed = missing { used[$0] }
                guard missed.isEmpty else {
                    try file.size <= size ? readAll() : read(missed)
                    continue
                }
            }
            try file.requireUnchanged()
            return result
        }
    }

    // MARK: - Pages

    /// Reads these pages and then some behind each. That takes at most half of what the limit
    /// leaves, so that something is left for the pages that ImageIO misses next.
    private func read(_ missed: [Range<Int>]) throws {
        for pages in missed {
            try read(pages: pages)
        }
        let ahead = readAhead / ReservedMemory.pageSize
        for pages in missed {
            let left = (maxBytesRead - bytesRead) / 2 / ReservedMemory.pageSize
            let end = min(isRead.count, pages.upperBound + min(ahead, left))
            try read(pages: pages.upperBound..<end)
        }
        readAhead *= 4
    }

    /// Reads those of the pages that aren't there yet.
    private func read(pages: Range<Int>) throws {
        for pages in missing(in: pages, where: { _ in true }) {
            let start = pages.lowerBound * ReservedMemory.pageSize
            let count = min(pages.upperBound * ReservedMemory.pageSize, file.size) - start
            guard bytesRead + count <= maxBytesRead else {
                throw Failure.tooLarge
            }
            let part = UnsafeMutableRawBufferPointer(start: memory.start + start, count: count)
            guard try file.read(into: part, from: start, isCanceled: isCanceled) == count else {
                // It became shorter.
                throw OriginalFile.Failure.changed
            }
            for page in pages {
                isRead[page] = true
            }
            bytesRead += count
        }
    }

    /// The pages that aren't there yet and that `isWanted` names, neighbors together.
    private func missing(in pages: Range<Int>? = nil, where isWanted: (Int) -> Bool) -> [Range<Int>] {
        var ranges: [Range<Int>] = []
        for page in pages ?? isRead.indices where !isRead[page] && isWanted(page) {
            if let last = ranges.last, last.upperBound == page {
                ranges[ranges.count - 1] = last.lowerBound..<page + 1
            } else {
                ranges.append(page..<page + 1)
            }
        }
        return ranges
    }
}

/// Memory that is reserved, but that macOS hands out page by page, once somebody uses it.
///
/// ImageIO may keep the bytes longer than the photo that they belong to, so each `Data` from here
/// holds on to this object, and the memory is given back with the last one.
private final class ReservedMemory {
    static let pageSize = Int(getpagesize())

    let start: UnsafeMutableRawPointer
    let pageCount: Int
    private let address: vm_address_t

    init?(byteCount: Int) {
        pageCount = (byteCount + Self.pageSize - 1) / Self.pageSize
        var address: vm_address_t = 0
        guard vm_allocate(mach_task_self_, &address, vm_size_t(pageCount * Self.pageSize), VM_FLAGS_ANYWHERE)
                == KERN_SUCCESS, let start = UnsafeMutableRawPointer(bitPattern: address) else {
            return nil
        }
        self.address = address
        self.start = start
    }

    deinit {
        vm_deallocate(mach_task_self_, address, vm_size_t(pageCount * Self.pageSize))
    }

    /// The first bytes, without copying them.
    func data(count: Int) -> Data {
        // The closure does nothing but keep `self` alive for as long as it exists itself.
        Data(bytesNoCopy: start, count: count, deallocator: .custom { _, _ in withExtendedLifetime(self) {} })
    }

    /// Which pages somebody has read or written, or nil if macOS doesn't say.
    func usedPages() -> [Bool]? {
        var answers = [CChar](repeating: 0, count: pageCount)
        guard mincore(start, pageCount * Self.pageSize, &answers) == 0 else {
            return nil
        }
        // In memory, or moved out of it since because the Mac was short of it.
        return answers.map { Int32($0) & (MINCORE_INCORE | MINCORE_PAGED_OUT) != 0 }
    }
}
