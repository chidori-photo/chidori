import Foundation
import ChidoriServices
import TestSupport

/// Photo files in memory. The content of one is only its size as text, such as
/// "40 30", and it decodes to gray pixels.
///
/// Reads and decodes can block like calls of `StalledReads`.
final class FakeLargePhotoLoader: LargePhotoLoader, @unchecked Sendable {
    struct Decode: Equatable {
        let content: String
        let size: LargePhotoSize
    }

    private let lock = NSLock()
    private var contents: [String: Result<String, LargePhotoError>] = [:]
    private var seenFiles: [String: PictureSource.SeenFile] = [:]
    private var readNames: [String] = []
    private var canceledNames: [String] = []
    private var decoded: [Decode] = []
    private var slowNames: Set<String> = []
    private var beforeRead: (@Sendable (String) throws -> Void)?
    private var beforeDecode: (@Sendable () throws -> Void)?
    private var threadsAreOwn = true

    /// The names of the files read so far, in order.
    var reads: [String] { lock.withLock { readNames } }
    /// The files whose reading ended because nobody needed them anymore.
    var canceledReads: [String] { lock.withLock { canceledNames } }
    var decodes: [Decode] { lock.withLock { decoded } }
    /// Whether no call ran on the main thread or on one of Swift's shared threads.
    var ranOnlyOnOwnThreads: Bool { lock.withLock { threadsAreOwn } }

    func setFile(_ path: String, _ content: String) {
        lock.withLock { contents[path] = .success(content) }
    }

    /// Sets what the file says about itself. Without it, the photo comes without that, as one that someone
    /// writes to while it is read.
    func setSeenFile(_ file: PictureSource.SeenFile, of path: String) {
        lock.withLock { seenFiles[path] = file }
    }

    func failReading(_ path: String, _ error: LargePhotoError) {
        lock.withLock { contents[path] = .failure(error) }
    }

    /// Makes reads of these files go on in small parts until they are canceled.
    func setSlow(_ names: String...) {
        lock.withLock { slowNames = Set(names) }
    }

    func setBeforeRead(_ action: @escaping @Sendable (String) throws -> Void) {
        lock.withLock { beforeRead = action }
    }

    func setBeforeDecode(_ action: @escaping @Sendable () throws -> Void) {
        lock.withLock { beforeDecode = action }
    }

    func readFile(atPath path: String, isCanceled: () -> Bool) throws -> ReadPicture {
        guard !isCanceled() else {
            throw CancellationError()
        }
        let name = String(path.split(separator: "/").last ?? "")
        let (action, isSlow) = lock.withLock {
            noteThread()
            readNames.append(name)
            return (beforeRead, slowNames.contains(name))
        }
        try action?(name)
        // Gives up after a while, so that a failing test can't go on forever.
        let end = hangDeadline()
        while isSlow, Date() < end {
            guard !isCanceled() else {
                lock.withLock { canceledNames.append(name) }
                throw CancellationError()
            }
            Thread.sleep(forTimeInterval: 0.001)
        }
        let (content, file) = lock.withLock { (contents[path], seenFiles[path]) }
        guard let content else {
            throw LargePhotoError.missing
        }
        return ReadPicture(data: Data(try content.get().utf8), file: file)
    }

    func decode(_ file: Data, at size: LargePhotoSize) throws(LargePhotoError) -> LargePhoto {
        let content = String(decoding: file, as: UTF8.self)
        let action = lock.withLock {
            noteThread()
            decoded.append(Decode(content: content, size: size))
            return beforeDecode
        }
        do {
            try action?()
        } catch {
            throw .damaged
        }
        guard !content.isEmpty else {
            throw .damaged
        }
        let numbers = content.split(separator: " ").compactMap { Int($0) }
        guard numbers.count == 2, let full = PixelSize(width: numbers[0], height: numbers[1]) else {
            throw .unsupported
        }
        var decodedSize = full
        if case .fit(let box) = size {
            let scale = min(
                1,
                Double(box.width) / Double(full.width),
                Double(box.height) / Double(full.height)
            )
            decodedSize = PixelSize(
                width: Int((Double(full.width) * scale).rounded()),
                height: Int((Double(full.height) * scale).rounded())
            ) ?? full
        }
        let count = decodedSize.width * decodedSize.height * LargePhoto.bytesPerPixel
        guard let photo = LargePhoto(
            size: decodedSize, fullSize: full, pixels: Data(repeating: 128, count: count)
        ) else {
            throw .damaged
        }
        return photo
    }

    /// Code on Swift's shared threads always belongs to a task.
    private func noteThread() {
        if Thread.isMainThread || withUnsafeCurrentTask(body: { $0 != nil }) {
            threadsAreOwn = false
        }
    }
}
