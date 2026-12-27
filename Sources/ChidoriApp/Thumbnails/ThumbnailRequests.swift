import Foundation
import ChidoriServices

/// Which thumbnails are being loaded, for whom, and how urgently.
///
/// Multiple owners (for example the grid and the filmstrip) share one request; canceling
/// one owner keeps the request alive for the others. Each request has one task that loads
/// the thumbnail. A visible request from any owner supersedes the task of a prefetch, because
/// the new one joins and promotes the same service job. Once that job is done, it only moves
/// forward in the queue for decoding.
///
/// It starts no tasks itself: `ask` says when one is needed, and `setTask` takes it.
struct ThumbnailRequests {
    /// One thumbnail that is being loaded.
    struct Request {
        /// The views that wait for it, and how urgently each of them does. Never empty.
        fileprivate(set) var owners: [UUID: ThumbnailPriority]
        /// How urgent it was when its task started.
        fileprivate(set) var priority: ThumbnailPriority
        /// The number of its task. Numbers are never used twice, so the result of a task that
        /// was canceled or superseded can't match a later request.
        fileprivate(set) var generation: Int
        /// When the file was modified that the task asked the thumbnail service for, or nil while
        /// it hasn't asked. Only tests need this.
        fileprivate(set) var sentModifiedAt: Int64?
        fileprivate var task: Task<Void, Never>?
        /// Tasks that were superseded. Canceling them before the new one has joined the service job
        /// would end that. So they go on until the new one is done or an owner leaves.
        fileprivate var retiredTasks: [Task<Void, Never>] = []
        /// How urgent it is while the thumbnail service makes it, for the newest task. Nil before.
        fileprivate var loadPriority: CurrentThumbnailPriority?
        /// How urgent it is while it waits to be decoded, or is being decoded. Nil before.
        fileprivate var decodePriority: CurrentThumbnailPriority?

        fileprivate init(_ owner: UUID, _ priority: ThumbnailPriority, generation: Int) {
            owners = [owner: priority]
            self.priority = priority
            self.generation = generation
        }

        fileprivate var effectivePriority: ThumbnailPriority { owners.values.max() ?? .prefetch }

        /// Adds an owner, or makes it more urgent for one. Returns whether it needs a new task,
        /// which then has the number `next`.
        fileprivate mutating func add(_ owner: UUID, _ added: ThumbnailPriority, next: Int) -> Bool {
            owners[owner] = max(owners[owner] ?? added, added)
            let effective = effectivePriority
            if let decodePriority {
                // A new task would load it again and decode it twice.
                decodePriority.value = effective
                return false
            }
            loadPriority?.value = effective
            guard effective > priority else {
                return false
            }
            if let task {
                retiredTasks.append(task)
            }
            priority = effective
            generation = next
            sentModifiedAt = nil
            return true
        }

        /// Removes an owner. Returns whether nobody is left.
        fileprivate mutating func remove(_ owner: UUID, _ canceled: ThumbnailPriority) -> Bool {
            guard let owned = owners[owner], canceled == .visible || owned == .prefetch else {
                return false
            }
            owners.removeValue(forKey: owner)
            guard !owners.isEmpty else {
                return true
            }
            // The others may only load it ahead.
            loadPriority?.value = effectivePriority
            decodePriority?.value = effectivePriority
            // The newest task still serves the remaining owners; the superseded ones are no
            // longer needed.
            cancelRetiredTasks()
            return false
        }

        fileprivate mutating func send(
            _ request: ThumbnailRequest, generation: Int
        ) -> CurrentThumbnailPriority? {
            guard self.generation == generation else {
                return nil
            }
            sentModifiedAt = request.modifiedAt
            let priority = CurrentThumbnailPriority(effectivePriority)
            loadPriority = priority
            return priority
        }

        fileprivate mutating func beginDecoding(generation: Int) -> CurrentThumbnailPriority? {
            guard self.generation == generation else {
                return nil
            }
            let priority = CurrentThumbnailPriority(effectivePriority)
            decodePriority = priority
            return priority
        }

        fileprivate mutating func cancelRetiredTasks() {
            guard !retiredTasks.isEmpty else {
                return
            }
            for task in retiredTasks {
                task.cancel()
            }
            retiredTasks.removeAll()
        }
    }

    /// Those that aren't done, by item.
    private(set) var running: [Int64: Request] = [:]
    /// The number of the task that started last.
    private(set) var lastGeneration = 0

    /// Notes that a view wants this thumbnail.
    ///
    /// - Returns: The number for the task that the caller has to start now, or nil if one that
    ///   is running is good enough.
    mutating func ask(for itemID: Int64, priority: ThumbnailPriority, owner: UUID) -> Int? {
        let next = lastGeneration + 1
        // `?.` changes the request in its place in the dictionary, without a copy.
        if let needsTask = running[itemID]?.add(owner, priority, next: next) {
            guard needsTask else {
                return nil
            }
        } else {
            running[itemID] = Request(owner, priority, generation: next)
        }
        lastGeneration = next
        return next
    }

    mutating func setTask(_ task: Task<Void, Never>, for itemID: Int64) {
        running[itemID]?.task = task
    }

    /// How urgently this owner waits for it, or nil if it doesn't.
    func priority(of itemID: Int64, for owner: UUID) -> ThumbnailPriority? {
        running[itemID]?.owners[owner]
    }

    /// The photos whose thumbnails this owner waits for, and how urgently. Those that are
    /// done aren't among them, so there are never more than fit into a view and beside it.
    func priorities(for owner: UUID) -> [Int64: ThumbnailPriority] {
        running.compactMapValues { $0.owners[owner] }
    }

    // MARK: - What a task says

    /// Whether the result of this task still counts.
    func isCurrent(_ generation: Int, for itemID: Int64) -> Bool {
        running[itemID]?.generation == generation
    }

    /// Notes that the task is about to ask the thumbnail service.
    ///
    /// - Returns: How urgent that is, also when it changes later, or nil if this task no
    ///   longer counts.
    mutating func send(
        _ request: ThumbnailRequest, for itemID: Int64, generation: Int
    ) -> CurrentThumbnailPriority? {
        running[itemID]?.send(request, generation: generation)
    }

    /// Notes that the task is about to decode the thumbnail.
    ///
    /// - Returns: How urgent that is, also when it changes later, or nil if this task no
    ///   longer counts.
    mutating func beginDecoding(_ itemID: Int64, generation: Int) -> CurrentThumbnailPriority? {
        running[itemID]?.beginDecoding(generation: generation)
    }

    /// Removes a request whose task is done. That one isn't canceled, but those it superseded are.
    mutating func finish(_ itemID: Int64) {
        var request = running.removeValue(forKey: itemID)
        request?.cancelRetiredTasks()
    }

    // MARK: - Canceling

    /// Cancels one owner's request. Canceling a prefetch never removes a visible owner; the
    /// task is canceled only when the last owner leaves.
    ///
    /// - Returns: Whether nobody waits for it anymore, so that it isn't loaded.
    mutating func cancel(_ itemID: Int64, priority: ThumbnailPriority, owner: UUID) -> Bool {
        guard running[itemID]?.remove(owner, priority) == true else {
            return false
        }
        cancel(itemID)
        return true
    }

    /// Cancels the request for all owners.
    mutating func cancel(_ itemID: Int64) {
        var request = running.removeValue(forKey: itemID)
        request?.task?.cancel()
        request?.cancelRetiredTasks()
    }

    mutating func cancelAll() {
        for request in running.values {
            request.task?.cancel()
            for task in request.retiredTasks {
                task.cancel()
            }
        }
        running.removeAll()
    }
}
