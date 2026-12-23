// Covers "Labels never move to a photo I didn't give them to" in
// features/indexing/folder-rescan.feature.
import Foundation
import Testing
import ChidoriDomain
@testable import ChidoriServices
@testable import ChidoriPersistence

/// Does random things to a library and keeps track of which photo the user gave
/// which label. After every step, and between the writes of a rescan, it compares
/// that with the catalog. Quitting at any of these moments leaves what it saw.
///
/// The capture date identifies a photo: a move, copy or edit keeps it, and every
/// other photo has its own.
private final class RandomLibrary: @unchecked Sendable {
    /// What the user wants: this photo has this label.
    private struct Wish: Hashable {
        let photo: Int64
        let label: Label
    }

    private struct File {
        var photo: Int64
        /// Stands for the bytes. Sixteen different files share each size.
        var bytes: Int64
        var isReadable = true
    }

    /// How a rescan or index job ends too early.
    private enum Ending: CaseIterable {
        case stop, disconnect, failedWrite
    }

    // The indexer calls back on other threads, while this one waits for it.
    private let lock = NSRecursiveLock()
    private let library: MoveLibrary
    private var random: SplitMix64
    private var files: [String: File] = [:]
    private var folders = ["Library/A", "Library/B", "Library/C"]
    private var nextNumber: Int64 = 1
    private var wishes: Set<Wish> = []
    /// The items at the last look, and the photos that labels belonged to.
    private var known: [Int64: MediaItem] = [:]
    private var labeledPhotos: [Int64: Int64] = [:]

    /// The check of all folders, or what is left of it.
    private var check: ScheduledRescan?
    /// How many times the running action calls back before it is interrupted.
    private var callsUntilEnding = 0

    private(set) var steps: [String] = []
    private(set) var problem: String?
    /// How many labels followed a moved photo, and how many a replaced one.
    private(set) var moves = 0
    private(set) var swaps = 0

    init(seed: UInt64) throws {
        random = SplitMix64(seed: seed)
        library = try MoveLibrary()
        for folder in folders {
            library.nas.addFolders(folder)
        }
    }

    func run(stepCount: Int) async throws {
        for _ in 0..<3 { addPhoto() }
        try await index(interrupted: false)
        try await rescan(limit: 50_000, interrupted: false)
        for _ in 0..<stepCount where problem == nil {
            try await step()
            look()
        }
    }

    private func step() async throws {
        switch Int.random(in: 0..<30, using: &random) {
        case 0: addPhoto()
        case 1...4: transfer(isCopy: false)
        case 5...8: transfer(isCopy: false, refill: true)
        case 9: transfer(isCopy: true)
        case 10: edit()
        case 11: replaceWithUnreadable()
        case 12: finishCopying()
        case 13: remove()
        case 14: renameFolder()
        case 15...17: label()
        case 18: try await rescanFolder(.folderOpen)
        case 19: try await rescanFolder(.scheduled)
        case 20...24: try await rescan(limit: 50_000, interrupted: false)
        case 25: try await rescan(limit: Int.random(in: 1...3, using: &random), interrupted: false)
        case 26: try await rescan(limit: 50_000, interrupted: true)
        case 27...28: try await index(interrupted: false)
        default: try await index(interrupted: true)
        }
    }

    // MARK: - Files

    private func number() -> Int64 {
        defer { nextNumber += 1 }
        return nextNumber
    }

    private func somePath() -> String {
        let name = ["IMG_0001.JPG", "IMG_0002.JPG"].randomElement(using: &random)!
        return folders.randomElement(using: &random)! + "/" + name
    }

    private func someFile() -> String? {
        files.keys.sorted().randomElement(using: &random)
    }

    private func put(_ file: File, _ path: String) {
        files[path] = file
        let digit = Array("0123456789abcdef")[Int(file.bytes % 16)]
        library.nas.addFile(
            path,
            size: 100 + file.bytes / 16,
            modified: file.bytes * 1_000 + file.bytes * 37 % 1_000,
            content: digit
        )
        library.nas.setCaptureDate(file.photo, of: path)
        library.nas.setUnreadable(path, !file.isReadable)
    }

    private func delete(_ path: String) {
        files[path] = nil
        library.nas.remove(path)
    }

    private func addPhoto() {
        let path = somePath()
        steps.append("new photo \(nextNumber) at \(path)")
        let new = number()
        put(File(photo: new, bytes: new), path)
    }

    /// Usually takes a labeled photo and keeps its name. `refill` puts another
    /// photo in the old place, as when an inbox is emptied and filled again.
    private func transfer(isCopy: Bool, refill: Bool = false) {
        let labeled = known.values
            .filter { $0.colorLabel != nil && files[$0.path.displayPath] != nil }
            .map(\.path.displayPath).sorted()
        guard let source = Bool.random(using: &random) ? labeled.randomElement(using: &random) : someFile(),
              let file = files[source] else { return }
        let keepsName = Int.random(in: 0..<4, using: &random) > 0
        let target = keepsName
            ? folders.randomElement(using: &random)! + "/" + source.suffix(12)
            : somePath()
        guard target != source, files[target] == nil || Int.random(in: 0..<4, using: &random) == 0 else { return }
        steps.append("\(isCopy ? "copy" : "move") \(source) to \(target)")
        if !isCopy { delete(source) }
        put(file, target)
        if refill {
            steps.append("new photo \(nextNumber) at \(source)")
            let new = number()
            put(File(photo: new, bytes: new), source)
        }
    }

    private func edit() {
        guard let path = someFile(), var file = files[path] else { return }
        file.bytes = number()
        steps.append("edit \(path), bytes \(file.bytes)")
        put(file, path)
    }

    /// Either another photo or an edit starts to be written there.
    private func replaceWithUnreadable() {
        guard let path = someFile(), var file = files[path] else { return }
        file.bytes = number()
        if Bool.random(using: &random) {
            file.photo = file.bytes
        }
        file.isReadable = false
        steps.append("unreadable photo \(file.photo) at \(path), bytes \(file.bytes)")
        put(file, path)
    }

    private func finishCopying() {
        for path in files.keys.sorted() {
            guard var file = files[path], !file.isReadable else { continue }
            file.isReadable = true
            file.bytes = number()
            steps.append("photo \(file.photo) at \(path) is readable, bytes \(file.bytes)")
            put(file, path)
        }
    }

    private func remove() {
        guard let path = someFile() else { return }
        steps.append("delete \(path)")
        delete(path)
    }

    private func renameFolder() {
        let index = Int.random(in: 0..<folders.count, using: &random)
        let old = folders[index]
        let new = "Library/\(number())"
        steps.append("rename \(old) to \(new)")
        folders[index] = new
        library.nas.addFolders(new)
        for (path, file) in files where path.hasPrefix(old + "/") {
            delete(path)
            put(file, new + path.dropFirst(old.count))
        }
        library.nas.remove(old)
    }

    // MARK: - The user

    /// Labels a photo as the catalog shows it, which may be out of date.
    private func label() {
        lock.withLock {
            look()
            guard problem == nil, let id = known.keys.sorted().randomElement(using: &random),
                  let item = known[id], let photo = item.captureDate else {
                return
            }
            let label = ([nil] + Label.allCases.prefix(2).map(Optional.some)).randomElement(using: &random)!
            steps.append("label item \(id), photo \(photo): \(label?.rawValue ?? "none")")
            do {
                _ = try library.catalog.database.setMediaItemColorLabel(itemID: id, label: label)
                let oldWish = item.colorLabel.flatMap { old in labeledPhotos[id].map { Wish(photo: $0, label: old) } }
                labeledPhotos[id] = label == nil ? nil : photo
                known[id] = try library.catalog.database.mediaItems(ids: [id]).first
                if let oldWish { withdraw(oldWish) }
                if let label { wishes.insert(Wish(photo: photo, label: label)) }
            } catch {
                problem = "labeling failed: \(error)"
            }
            look()
        }
    }

    /// The user took this label away, unless a copy of the photo still has it.
    private func withdraw(_ wish: Wish) {
        let isLeft = known.values.contains { $0.colorLabel == wish.label && labeledPhotos[$0.id] == wish.photo }
        if !isLeft { wishes.remove(wish) }
    }

    // MARK: - Rescans and index jobs

    private func rescanFolder(_ policy: RescanPolicy) async throws {
        let indexed = try library.catalog.database.folders().filter { $0.indexState == .indexed && !$0.isMissing }
        guard let folder = indexed.randomElement(using: &random) else { return }
        steps.append("rescan \(folder.path.displayPath), \(policy)")
        await watch(interrupted: false) { [library] in
            _ = try await library.indexer.rescanFolder(folder.id, policy: policy)
        }
    }

    private func rescan(limit: Int, interrupted: Bool) async throws {
        steps.append("rescan everything, limit \(limit)")
        // An interrupted check goes on later, as in the app, also after changes.
        if check == nil || limit != 50_000 {
            check = ScheduledRescan(hashingLimit: limit)
        }
        await watch(interrupted: interrupted) { [self] in
            var check = lock.withLock { self.check } ?? ScheduledRescan()
            defer { lock.withLock { self.check = check } }
            try await library.indexer.rescanScheduledFolders(&check)
            check = ScheduledRescan()
        }
    }

    private func index(interrupted: Bool) async throws {
        steps.append("index everything")
        await watch(interrupted: interrupted) { [library] in
            // An interrupted job is resumed instead.
            _ = try? queueEverything(library.catalog)
            _ = try await library.indexer.runNextJob()
        }
    }

    /// Runs `action`, and lets the user label photos in between.
    private func watch(interrupted: Bool, _ action: @escaping @Sendable () async throws -> Void) async {
        let ending = interrupted ? Ending.allCases.randomElement(using: &random) : nil
        callsUntilEnding = Int.random(in: 1...8, using: &random)
        let labelChance = Int.random(in: 0...2, using: &random)
        // Sometimes one file can't be looked up.
        let unknownPath = Int.random(in: 0..<5, using: &random) == 0 ? somePath() : nil
        if let unknownPath {
            steps.append("  no lookup of \(unknownPath)")
            library.nas.failLookup(of: unknownPath, .permissionDenied)
        }
        /// Returns whether the action has to end here.
        let between: @Sendable () -> Bool = { [self] in
            lock.withLock {
                look()
                if Int.random(in: 0..<10, using: &random) < labelChance { label() }
                callsUntilEnding -= 1
                guard callsUntilEnding == 0, let ending else { return false }
                steps.append("  \(ending)")
                if ending == .failedWrite {
                    library.catalog.writer.setMediaFailure(.storageFailure)
                }
                return true
            }
        }
        library.catalog.writer.setBeforeMatch { _ = between() }
        library.nas.setBeforeMetadata { _ in _ = between() }
        library.nas.setBeforeHash { _ in
            guard between() else { return }
            switch ending {
            case .stop: throw CancellationError()
            case .disconnect: throw ContentHashingError.unavailable
            case .failedWrite, nil: break
            }
        }
        do {
            try await action()
        } catch {
            if !interrupted { steps.append("  ended with \(error)") }
        }
        library.catalog.writer.setBeforeMatch(nil)
        library.catalog.writer.setMediaFailure(nil)
        library.nas.setBeforeMetadata(nil)
        library.nas.setBeforeHash(nil)
        if let unknownPath { library.nas.failLookup(of: unknownPath, nil) }
    }

    // MARK: - Comparing

    /// Compares the catalog with what the user wants.
    private func look() {
        lock.withLock {
            guard problem == nil else { return }
            do {
                let now = try library.allItems()
                let before = known
                known = Dictionary(uniqueKeysWithValues: now.map { ($0.id, $0) })
                for item in now { try look(at: item, before: before[item.id]) }
                labeledPhotos = labeledPhotos.filter { known[$0.key]?.colorLabel != nil }
                for wish in wishes.sorted(by: { $0.photo < $1.photo }) where !now.contains(where: {
                    $0.colorLabel == wish.label && labeledPhotos[$0.id] == wish.photo
                }) {
                    problem = "photo \(wish.photo) lost its label \(wish.label)"
                }
            } catch {
                problem = "reading the catalog failed: \(error)"
            }
        }
    }

    private struct WrongPhoto: Error, CustomStringConvertible {
        let description: String
    }

    private func look(at item: MediaItem, before: MediaItem?) throws {
        guard let label = item.colorLabel else { return }
        // An unreadable file has no date, but the label still has its photo.
        guard let photo = item.replacedPhoto?.captureDate ?? item.captureDate ?? labeledPhotos[item.id] else {
            throw WrongPhoto(description: "item \(item.id) has the label \(label) for no photo")
        }
        // Without a fingerprint, or without a readable file since then, a photo
        // can't be found again. Its label then stays under the name, which
        // decision 0017 accepts.
        let wasUnprotected = before.map {
            $0.colorLabel == label && !$0.isMissing && $0.replacedPhoto == nil
                && ($0.contentFingerprint == nil || $0.kind == .unsupported)
        } ?? false
        if let earlier = labeledPhotos[item.id], before?.colorLabel == label, earlier != photo {
            guard wasUnprotected else {
                throw WrongPhoto(description: "item \(item.id) took \(label) from \(earlier) to \(photo): \(item)")
            }
            labeledPhotos[item.id] = photo
            withdraw(Wish(photo: earlier, label: label))
            wishes.insert(Wish(photo: photo, label: label))
        }
        labeledPhotos[item.id] = photo
        guard wishes.contains(Wish(photo: photo, label: label)) else {
            throw WrongPhoto(description: "item \(item.id) has \(label) for photo \(photo): \(item)")
        }
        // An item that forgot its photo could still pass for it.
        if item.kind == .unsupported, !item.isMissing, item.replacedPhoto == nil, !wasUnprotected,
           before?.colorLabel == label, before?.contentFingerprint != item.contentFingerprint {
            throw WrongPhoto(description: "item \(item.id) forgot photo \(photo): \(item)")
        }
        if let before, before.colorLabel == label, before.path != item.path {
            if before.replacedPhoto != nil, item.replacedPhoto == nil, !before.isMissing {
                swaps += 1
            } else {
                moves += 1
            }
        }
    }
}

// Every seed is one fixed series of steps, so a failure can be repeated.
@Test func randomChangesNeverMisplaceOrLoseALabel() async throws {
    let results = try await withThrowingTaskGroup(of: RandomLibrary.self) { group in
        for seed in UInt64(1)...100 {
            group.addTask {
                let library = try RandomLibrary(seed: seed)
                try await library.run(stepCount: 60)
                if let problem = library.problem {
                    Issue.record("Seed \(seed): \(problem)\n\(library.steps.joined(separator: "\n"))")
                }
                return library
            }
        }
        return try await group.reduce(into: []) { $0.append($1) }
    }
    // Otherwise nothing was tested.
    #expect(results.reduce(0) { $0 + $1.moves } > 40)
    #expect(results.reduce(0) { $0 + $1.swaps } > 20)
}
