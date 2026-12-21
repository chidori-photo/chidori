import Foundation
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriPersistence


func request(
    itemID: Int64,
    path: String,
    kind: MediaKind = .photo,
    volumeID: Int64 = 1,
    fileSize: Int64 = 100,
    modifiedAt: Int64 = 1_000,
    editVersion: Int64 = 0
) throws -> ThumbnailRequest {
    try ThumbnailRequest(
        itemID: itemID,
        kind: kind,
        absolutePath: "/Volumes/library/\(path)",
        volumeID: volumeID,
        relativePath: try RelativePath("Library/\(path)"),
        fileSize: fileSize,
        modifiedAt: modifiedAt,
        editVersion: editVersion
    )
}

func jpeg(tag: UInt8) -> Data {
    Data([0xFF, 0xD8, 0xFF, 0xE0, tag, 0x01, 0x02, 0xFF, 0xD9])
}

func key(for request: ThumbnailRequest, spec: ThumbnailSpec = .current) throws -> ThumbnailKey {
    try ThumbnailKey.make(
        spec: spec,
        volumeID: request.volumeID,
        path: request.relativePath,
        fileSize: request.fileSize,
        modifiedAt: request.modifiedAt,
        editVersion: request.editVersion
    )
}

final class TestClock: CatalogClock, @unchecked Sendable {
    private let lock = NSLock()
    private var value: Int64

    init(_ value: Int64 = 10) {
        self.value = value
    }

    func nowMilliseconds() -> Int64 {
        lock.lock()
        defer { lock.unlock() }
        return value
    }

    func set(_ value: Int64) {
        lock.lock()
        self.value = value
        lock.unlock()
    }

    func advance(_ delta: Int64) {
        lock.lock()
        value += delta
        lock.unlock()
    }
}

final class TestGenerator: ThumbnailGenerator, @unchecked Sendable {
    typealias Operation = @Sendable (String, MediaKind, ThumbnailSpec) async throws -> Data

    private let lock = NSLock()
    private let operation: Operation
    private var recordedCalls: [String] = []
    private var activeCount = 0
    private var highestActive = 0
    private var startWaiters: [String: [CheckedContinuation<Void, Never>]] = [:]

    init(
        operation: @escaping Operation = { _, _, _ in jpeg(tag: 1) }
    ) {
        self.operation = operation
    }

    private func beginCall(path: String) -> [CheckedContinuation<Void, Never>] {
        lock.lock()
        defer { lock.unlock() }
        recordedCalls.append(path)
        activeCount += 1
        highestActive = max(highestActive, activeCount)
        return startWaiters.removeValue(forKey: path) ?? []
    }

    private func endCall() {
        lock.lock()
        activeCount -= 1
        lock.unlock()
    }

    func thumbnailJPEG(
        atPath path: String,
        kind: MediaKind,
        spec: ThumbnailSpec
    ) async throws -> Data {
        let waiters = beginCall(path: path)
        for waiter in waiters {
            waiter.resume()
        }
        defer { endCall() }
        return try await operation(path, kind, spec)
    }

    func calls() -> [String] {
        lock.lock()
        defer { lock.unlock() }
        return recordedCalls
    }

    func maxActive() -> Int {
        lock.lock()
        defer { lock.unlock() }
        return highestActive
    }

    private func hasStarted(_ path: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return recordedCalls.contains(path)
    }

    func waitUntilStarted(_ path: String) async {
        for _ in 0..<200 {
            if hasStarted(path) {
                return
            }
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
    }
}

final class TestGate: @unchecked Sendable {
    private let lock = NSLock()
    private var isOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        await withCheckedContinuation { continuation in
            lock.lock()
            if isOpen {
                lock.unlock()
                continuation.resume()
            } else {
                waiters.append(continuation)
                lock.unlock()
            }
        }
    }

    func open() {
        lock.lock()
        isOpen = true
        let pending = waiters
        waiters.removeAll()
        lock.unlock()
        for waiter in pending {
            waiter.resume()
        }
    }
}

final class TestFileStore: ThumbnailFileStore, @unchecked Sendable {
    private let lock = NSLock()
    private var files: [String: Data] = [:]

    func readThumbnail(for key: ThumbnailKey) throws -> Data? {
        lock.lock()
        defer { lock.unlock() }
        guard let data = files[key.hex] else { return nil }
        guard data.count >= 4, data.first == 0xFF, data.last == 0xD9 else {
            files.removeValue(forKey: key.hex)
            return nil
        }
        return data
    }

    func writeThumbnail(_ data: Data, for key: ThumbnailKey) throws {
        guard data.count >= 4, data.first == 0xFF, data.last == 0xD9 else {
            throw ThumbnailCacheError.invalidEntry
        }
        lock.lock()
        files[key.hex] = data
        lock.unlock()
    }

    func removeThumbnail(for key: ThumbnailKey) throws {
        lock.lock()
        files.removeValue(forKey: key.hex)
        lock.unlock()
    }

    func contains(_ key: ThumbnailKey) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return files[key.hex] != nil
    }

    func setRaw(_ data: Data?, for key: ThumbnailKey) {
        lock.lock()
        if let data {
            files[key.hex] = data
        } else {
            files.removeValue(forKey: key.hex)
        }
        lock.unlock()
    }

    func keys() -> [ThumbnailKey] {
        lock.lock()
        let hexes = Array(files.keys)
        lock.unlock()
        return hexes.compactMap { try? ThumbnailKey(hex: $0) }
    }
}

final class TestCacheIndex: ThumbnailCacheIndex, @unchecked Sendable {
    private let lock = NSLock()
    private var rows: [String: ThumbnailCacheEntry] = [:]
    private var recordedUpserts: [ThumbnailKey] = []
    private var recordedTouches: [([ThumbnailKey], Int64)] = []
    private var recordedRemovals: [[ThumbnailKey]] = []

    func entry(for key: ThumbnailKey) throws -> ThumbnailCacheEntry? {
        lock.lock()
        defer { lock.unlock() }
        return rows[key.hex]
    }

    func upsert(_ entry: ThumbnailCacheEntry) throws {
        lock.lock()
        rows[entry.key.hex] = entry
        recordedUpserts.append(entry.key)
        lock.unlock()
    }

    func touch(keys: [ThumbnailKey], at timestamp: Int64) throws {
        guard timestamp >= 0 else {
            throw ThumbnailCacheError.invalidEntry
        }
        lock.lock()
        defer { lock.unlock() }
        recordedTouches.append((keys, timestamp))
        for key in keys {
            guard let old = rows[key.hex] else { continue }
            rows[key.hex] = try ThumbnailCacheEntry(
                key: old.key,
                itemID: old.itemID,
                spec: old.spec,
                editVersion: old.editVersion,
                fileSize: old.fileSize,
                lastAccess: timestamp
            )
        }
    }

    func entries() throws -> [ThumbnailCacheEntry] {
        lock.lock()
        defer { lock.unlock() }
        return rows.values.sorted {
            ($0.lastAccess, $0.key.hex) < ($1.lastAccess, $1.key.hex)
        }
    }

    func totalBytes() throws -> Int64 {
        try entries().reduce(0) { $0 + $1.fileSize }
    }

    func remove(keys: [ThumbnailKey]) throws {
        lock.lock()
        recordedRemovals.append(keys)
        for key in keys {
            rows.removeValue(forKey: key.hex)
        }
        lock.unlock()
    }

    func upserts() -> [ThumbnailKey] {
        lock.lock()
        defer { lock.unlock() }
        return recordedUpserts
    }

    func touches() -> [([ThumbnailKey], Int64)] {
        lock.lock()
        defer { lock.unlock() }
        return recordedTouches
    }

    func removals() -> [[ThumbnailKey]] {
        lock.lock()
        defer { lock.unlock() }
        return recordedRemovals
    }

    func setEntry(_ entry: ThumbnailCacheEntry?) throws {
        lock.lock()
        if let entry {
            rows[entry.key.hex] = entry
        } else if let key = entry?.key {
            rows.removeValue(forKey: key.hex)
        }
        lock.unlock()
    }

    func clearRow(_ key: ThumbnailKey) {
        lock.lock()
        rows.removeValue(forKey: key.hex)
        lock.unlock()
    }

    func contains(_ key: ThumbnailKey) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return rows[key.hex] != nil
    }
}

final class TestCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    func increment() -> Int {
        lock.lock()
        defer { lock.unlock() }
        count += 1
        return count
    }
}

func budget(high: Int64, low: Int64) throws -> ThumbnailCacheBudget {
    try ThumbnailCacheBudget(highWaterBytes: high, lowWaterBytes: low)
}
