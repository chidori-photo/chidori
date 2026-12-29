import Foundation
import Testing
import ChidoriDomain
import ChidoriServices
import TestSupport
@testable import ChidoriApp

struct AlwaysPresentMediaFileProbe: MediaItemFileProbing {
    func isPresent(atPath path: String) throws -> Bool {
        true
    }

    func isFolderPresent(atPath path: String) throws -> Bool {
        true
    }
}

@MainActor
final class FakeMediaItemActionPerformer: MediaItemActionPerforming {
    var performed: [ResolvedMediaItemAction] = []
    var revealedFolders: [String] = []
    var error: MediaItemActionError?

    nonisolated init() {}

    func perform(_ target: ResolvedMediaItemAction) async throws {
        performed.append(target)
        if let error {
            throw error
        }
    }

    func revealFolder(atPath path: String) async throws {
        revealedFolders.append(path)
        if let error {
            throw error
        }
    }
}

/// One call, by default the first, blocks until the test opens the gate, like a
/// lookup on a NAS that doesn't answer. All others succeed at once.
final class StallingLookup: MediaItemFileProbing, @unchecked Sendable {
    private let lock = NSLock()
    private let gate = AppTestGate()
    private let blockedCall: Int
    private var calls = 0

    init(blockedCall: Int = 1) {
        self.blockedCall = blockedCall
    }

    /// Whether the call that blocks has begun.
    var hasStarted: Bool { lock.withLock { calls >= blockedCall } }

    func end() {
        gate.open()
    }

    private func lookUp() {
        let blocks = lock.withLock {
            calls += 1
            return calls == blockedCall
        }
        if blocks {
            gate.blockUntilOpen()
        }
    }

    func isPresent(atPath path: String) throws -> Bool {
        lookUp()
        return true
    }

    func isFolderPresent(atPath path: String) throws -> Bool {
        lookUp()
        return true
    }

    /// Its lookups of the volume count as calls too.
    var mountResolver: FakeMountResolver {
        FakeMountResolver(path: "/Volumes/Test", beforeLookup: { self.lookUp() })
    }
}

/// Lets a test decide when the time limit passes.
final class ActionTimeLimit: @unchecked Sendable {
    private let lock = NSLock()
    private var waiting: [@Sendable () -> Void] = []

    var isRunning: Bool { lock.withLock { !waiting.isEmpty } }

    func schedule(_ action: @escaping @Sendable () -> Void) {
        lock.withLock { waiting.append(action) }
    }

    func pass() {
        let actions = lock.withLock {
            defer { waiting.removeAll() }
            return waiting
        }
        actions.forEach { $0() }
    }
}

/// Another photo that the same item stood for, before or after this one.
func anotherPhoto(for item: MediaItem) throws -> MediaItem {
    try MediaItem(
        id: item.id, volumeID: item.volumeID, folderID: item.folderID, kind: item.kind,
        path: try RelativePath("Library/another.\(item.displayName.split(separator: ".").last ?? "jpg")"),
        metadata: item.metadata, fileSize: item.fileSize + 1,
        modifiedAt: item.modifiedAt, dateAdded: item.dateAdded, contentFingerprint: nil)
}
