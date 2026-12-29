import Synchronization
import ChidoriDomain
import ChidoriServices

/// Reads made-up details of photos and videos, and remembers which files it was asked for.
///
/// Without any arguments, it can read every file but those whose names end with "broken". A test
/// that needs more brings functions: `before` to hold a read up or make it fail, and `photo` and
/// `video` for other details.
public final class FakeDecoder: ImageDecoder {
    private struct State {
        var before: (@Sendable (String) throws -> Void)?
        var photoError: ImageDecodingError?
        var videoError: ImageDecodingError?
        var photoPaths: [String] = []
        var videoPaths: [String] = []
    }

    private let state: Mutex<State>
    private let photo: @Sendable (String) throws -> PhotoMetadata
    private let video: @Sendable (String, ReadCancellation) throws -> VideoMetadata

    /// - Parameter videoError: Why no video can be read, such as `toolUnavailable` without ffprobe.
    /// - Parameter before: Runs at the start of each read with the file's path. The read fails if
    ///   it throws.
    public init(
        videoError: ImageDecodingError? = nil,
        photo: @escaping @Sendable (_ path: String) throws -> PhotoMetadata = FakeDecoder.photo(atPath:),
        video: @escaping @Sendable (_ path: String, _ cancellation: ReadCancellation) throws -> VideoMetadata
            = FakeDecoder.video(atPath:cancellation:),
        before: (@Sendable (_ path: String) throws -> Void)? = nil
    ) {
        state = Mutex(State(before: before, videoError: videoError))
        self.photo = photo
        self.video = video
    }

    /// The photos that were tried to read so far, in that order.
    public var photoPaths: [String] { state.withLock { $0.photoPaths } }
    public var videoPaths: [String] { state.withLock { $0.videoPaths } }

    public func setBefore(_ action: (@Sendable (_ path: String) throws -> Void)?) {
        state.withLock { $0.before = action }
    }

    /// Sets why no photo can be read, or nil if they can.
    public func setPhotoError(_ error: ImageDecodingError?) {
        state.withLock { $0.photoError = error }
    }

    public func setVideoError(_ error: ImageDecodingError?) {
        state.withLock { $0.videoError = error }
    }

    public func photoMetadata(atPath path: String) throws -> PhotoMetadata {
        let (before, error) = state.withLock {
            $0.photoPaths.append(path)
            return ($0.before, $0.photoError)
        }
        // Not while the lock is held, because it may wait for the test.
        try before?(path)
        if let error {
            throw error
        }
        return try photo(path)
    }

    public func videoMetadata(atPath path: String, cancellation: ReadCancellation) throws -> VideoMetadata {
        guard !cancellation.isCanceled else {
            throw CancellationError()
        }
        let (before, error) = state.withLock {
            $0.videoPaths.append(path)
            return ($0.before, $0.videoError)
        }
        do {
            try before?(path)
            if let error {
                throw error
            }
            return try video(path, cancellation)
        } catch where cancellation.isCanceled {
            // As the port requires, whatever else went wrong.
            throw CancellationError()
        }
    }

    /// What it reads from a photo, unless a test says otherwise.
    public static func photo(atPath path: String) throws -> PhotoMetadata {
        guard !path.hasSuffix("broken.jpg") else {
            throw ImageDecodingError.invalidMetadata
        }
        return try PhotoMetadata(captureDate: 100, width: 100, height: 50, orientation: .up)
    }

    /// What it reads from a video, unless a test says otherwise.
    public static func video(atPath path: String, cancellation: ReadCancellation) throws -> VideoMetadata {
        guard !path.hasSuffix("broken.mkv") else {
            throw ImageDecodingError.unreadable
        }
        return try VideoMetadata(
            captureDate: 222, width: 640, height: 480, durationMilliseconds: 3_000, codec: "h264"
        )
    }
}

public extension ImageDecoder {
    /// For tests that don't cancel the read.
    func videoMetadata(atPath path: String) throws -> VideoMetadata {
        try videoMetadata(atPath: path, cancellation: ReadCancellation())
    }
}
