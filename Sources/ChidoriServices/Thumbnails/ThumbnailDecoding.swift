import Foundation
import ChidoriDomain
import Synchronization

/// How urgent a thumbnail is at the moment. That changes while it waits to be read or decoded,
/// when its photo scrolls into view or out of it.
///
/// The views change it on the main thread, and `ThumbnailService` and `ThumbnailDecoding` read
/// it when they choose the next one. `Mutex` is a lock around a value. It lets both do so at
/// once, without an `await` that would leave time for the value to change again.
public final class CurrentThumbnailPriority: Sendable {
    private struct State {
        var value: ThumbnailPriority
        var visibleSince: ContinuousClock.Instant?
        /// What counts the time in view as waiting, while the thumbnail is being made.
        var wait: UserWaits.Wait?
    }

    private let stored: Mutex<State>

    public init(_ priority: ThumbnailPriority) {
        stored = Mutex(State(value: priority, visibleSince: priority == .visible ? .now : nil))
    }

    public var value: ThumbnailPriority {
        get { stored.withLock { $0.value } }
        set {
            stored.withLock { state in
                // Set to the same, such as when another view asks for the photo too, it keeps its place.
                guard newValue != state.value else {
                    return
                }
                state.value = newValue
                state.visibleSince = newValue == .visible ? .now : nil
                state.wait?.set(isWaiting: newValue == .visible)
            }
        }
    }

    /// Since when the photo has been in view, or nil if it isn't.
    var visibleSince: ContinuousClock.Instant? { stored.withLock { $0.visibleSince } }

    /// Lets `wait` count for as long as the photo is in view, until the next call. Nil ends it.
    func count(as wait: UserWaits.Wait?) {
        stored.withLock { state in
            state.wait?.set(isWaiting: false)
            state.wait = wait
            wait?.set(isWaiting: state.value == .visible)
        }
    }
}

/// Decodes thumbnails away from the main thread, a few at a time.
///
/// Decoding has a queue of its own. In that of `ThumbnailService`, thumbnails from the cache
/// would wait for others that are still read from the NAS.
public actor ThumbnailDecoding {
    private struct Waiting {
        let id: Int
        let priority: CurrentThumbnailPriority
        let turn: CheckedContinuation<Void, any Error>
    }

    private let decoder: any ThumbnailDecoder
    private let maxDecodes: Int
    private var running = 0
    private var waiting: [Waiting] = []
    private var lastWaitingID = 0

    /// Only tests need this, to know that a thumbnail waits.
    var waitingCount: Int { waiting.count }

    /// - Parameter maxDecodes: How many to decode at once. Each takes about a millisecond,
    ///   so four fill a window in a few frames and leave most processor cores to the rest.
    public init(decoder: any ThumbnailDecoder, maxDecodes: Int = 4) {
        self.decoder = decoder
        self.maxDecodes = max(1, maxDecodes)
    }

    /// Decodes a thumbnail that `service` just returned.
    ///
    /// If a file from the cache is damaged, it is made again, but only once: another damaged
    /// one would only cost more reads from the NAS. No damaged file stays in the cache. A
    /// file that couldn't be decoded for lack of memory isn't damaged, so it does stay.
    ///
    /// - Parameters:
    ///   - priority: Counts when the next thumbnail is chosen, so change it while this one
    ///     waits instead of asking again.
    ///   - makeRequest: Runs only if the thumbnail has to be made again, because it may have
    ///     to wait until the NAS tells where it is mounted.
    /// - Throws: `LargePhotoError` if there is no good thumbnail, `CancellationError` if the
    ///   calling task was canceled before its turn came, or what `service` or `makeRequest`
    ///   throws.
    public func photo(
        of result: ThumbnailResult,
        priority: CurrentThumbnailPriority,
        from service: ThumbnailService,
        makingAgainWith makeRequest: @Sendable () async throws -> ThumbnailRequest
    ) async throws -> LargePhoto {
        do {
            return try await decode(result, priority)
        } catch let error as LargePhotoError where error != .noMemory {
            await service.discardDamagedThumbnail(result)
            guard result.cacheHit else {
                throw error
            }
        }
        let request = try await makeRequest()
        let new = try await service.requestThumbnail(for: request, priority: priority)
        do {
            return try await decode(new, priority)
        } catch let error as LargePhotoError where error != .noMemory {
            await service.discardDamagedThumbnail(new)
            throw error
        }
    }

    private func decode(_ thumbnail: ThumbnailResult, _ priority: CurrentThumbnailPriority) async throws -> LargePhoto {
        if running < maxDecodes {
            running += 1
        } else {
            // The one that ends hands its place over, so `running` stays the same.
            try await waitForTurn(priority)
        }
        defer { endTurn() }
        // It can also be canceled right after its turn came.
        try Task.checkCancellation()
        var photo = try await Self.run(decoder, thumbnail.data)
        photo.source = thumbnail.source
        return photo
    }

    /// Returns when this one may decode. If it is canceled first, it leaves the queue and throws,
    /// so that it doesn't keep its file in memory.
    ///
    /// Whoever takes an entry out of `waiting` resumes it, in one step without an `await`. So
    /// each is resumed exactly once, and one that left never had a turn to hand over.
    private func waitForTurn(_ priority: CurrentThumbnailPriority) async throws {
        lastWaitingID += 1
        let id = lastWaitingID
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation {
                waiting.append(Waiting(id: id, priority: priority, turn: $0))
            }
        } onCancel: {
            // Runs on any thread, so it needs a task to get into the actor. The actor lets that
            // in only once the entry is in the queue, even if the cancellation came before.
            Task { await self.leaveQueue(id) }
        }
    }

    private func leaveQueue(_ id: Int) {
        // Not there anymore if its turn came first.
        guard let index = waiting.firstIndex(where: { $0.id == id }) else {
            return
        }
        waiting.remove(at: index).turn.resume(throwing: CancellationError())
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
