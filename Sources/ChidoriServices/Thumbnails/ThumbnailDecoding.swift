import Foundation
import ChidoriDomain

/// Decodes thumbnails away from the main thread, a few at a time.
///
/// Decoding has a queue of its own. In that of `ThumbnailService`, thumbnails from the cache
/// would wait for others that are still read from the NAS.
public actor ThumbnailDecoding {
    private struct Waiting {
        let priority: ThumbnailPriority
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
    /// one would only cost more reads from the NAS. No damaged file stays in the cache.
    ///
    /// - Throws: `LargePhotoError` if there is no good thumbnail, `CancellationError` if the
    ///   calling task was canceled before its turn came, or what `service` throws.
    public func photo(
        of result: ThumbnailResult,
        for request: ThumbnailRequest,
        priority: ThumbnailPriority,
        from service: ThumbnailService
    ) async throws -> LargePhoto {
        do {
            return try await decode(result.data, priority)
        } catch let error as LargePhotoError {
            await service.discardDamagedThumbnail(result)
            guard result.cacheHit else {
                throw error
            }
        }
        let new = try await service.requestThumbnail(for: request, priority: priority)
        do {
            return try await decode(new.data, priority)
        } catch let error as LargePhotoError {
            await service.discardDamagedThumbnail(new)
            throw error
        }
    }

    private func decode(_ jpeg: Data, _ priority: ThumbnailPriority) async throws -> LargePhoto {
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
        let next = waiting.firstIndex { $0.priority == .visible } ?? 0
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
