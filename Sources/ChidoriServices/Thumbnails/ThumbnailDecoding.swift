import Foundation
import ChidoriDomain
import Synchronization

/// How urgent a thumbnail is at the moment. That changes while it waits to be decoded, when
/// its photo scrolls into view or out of it.
///
/// The views change it on the main thread, and `ThumbnailDecoding` reads it when it chooses
/// the next one. `Mutex` is a lock around a value. It lets both do so at once, without an
/// `await` that would leave time for the value to change again.
public final class CurrentThumbnailPriority: Sendable {
    private let stored: Mutex<ThumbnailPriority>

    public init(_ priority: ThumbnailPriority) {
        stored = Mutex(priority)
    }

    public var value: ThumbnailPriority {
        get { stored.withLock { $0 } }
        set { stored.withLock { $0 = newValue } }
    }
}

/// Decodes thumbnails away from the main thread, a few at a time.
///
/// Decoding has a queue of its own. In that of `ThumbnailService`, thumbnails from the cache
/// would wait for others that are still read from the NAS.
public actor ThumbnailDecoding {
    private struct Waiting {
        let priority: CurrentThumbnailPriority
        let turn: CheckedContinuation<Void, Never>
    }

    private let decoder: any ThumbnailDecoder
    private let maxDecodes: Int
    private var running = 0
    private var waiting: [Waiting] = []

    /// Only tests need this, to know that a thumbnail waits.
    var waitingCount: Int { waiting.count }

    /// - Parameter maxDecodes: How many to decode at once. Each takes about a millisecond,
    ///   so four fill a window in a few frames and leave most processor cores to the rest.
    public init(decoder: any ThumbnailDecoder, maxDecodes: Int = 4) {
        self.decoder = decoder
        self.maxDecodes = max(1, maxDecodes)
    }

    /// Decodes a thumbnail that `service` just returned for `request`.
    ///
    /// If a file from the cache is damaged, it is made again, but only once: another damaged
    /// one would only cost more reads from the NAS. No damaged file stays in the cache. A
    /// file that couldn't be decoded for lack of memory isn't damaged, so it does stay.
    ///
    /// - Parameter priority: Counts when the next thumbnail is chosen, so change it while
    ///   this one waits instead of asking again.
    /// - Throws: `LargePhotoError` if there is no good thumbnail, `CancellationError` if the
    ///   calling task was canceled before its turn came, or what `service` throws.
    public func photo(
        of result: ThumbnailResult,
        for request: ThumbnailRequest,
        priority: CurrentThumbnailPriority,
        from service: ThumbnailService
    ) async throws -> LargePhoto {
        do {
            return try await decode(result.data, priority)
        } catch let error as LargePhotoError where error != .noMemory {
            await service.discardDamagedThumbnail(result)
            guard result.cacheHit else {
                throw error
            }
        }
        // As if in view, because the service wouldn't notice if that changes now. This is rare
        // enough that nothing in view waits for long.
        let new = try await service.requestThumbnail(for: request, priority: .visible)
        do {
            return try await decode(new.data, priority)
        } catch let error as LargePhotoError where error != .noMemory {
            await service.discardDamagedThumbnail(new)
            throw error
        }
    }

    private func decode(_ jpeg: Data, _ priority: CurrentThumbnailPriority) async throws -> LargePhoto {
        if running < maxDecodes {
            running += 1
        } else {
            // The one that ends hands its place over, so `running` stays the same.
            await withCheckedContinuation { waiting.append(Waiting(priority: priority, turn: $0)) }
        }
        defer { endTurn() }
        // A canceled one keeps its place in the queue, because its turn ends right here.
        try Task.checkCancellation()
        return try await Self.run(decoder, jpeg)
    }

    private func endTurn() {
        guard !waiting.isEmpty else {
            running -= 1
            return
        }
        let next = waiting.firstIndex { $0.priority.value == .visible } ?? 0
        waiting.remove(at: next).turn.resume()
    }

    /// `@concurrent` makes this run on one of Swift's shared threads and not in the actor,
    /// which could decode only one at a time. Those threads are for short work like this
    /// that never waits for anything.
    @concurrent
    private static func run(_ decoder: any ThumbnailDecoder, _ jpeg: Data) async throws -> LargePhoto {
        try decoder.decodeThumbnail(jpeg)
    }
}
