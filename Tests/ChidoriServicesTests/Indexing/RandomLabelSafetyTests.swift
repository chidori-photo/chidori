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
/// Every version of a file has its own size and time, and the test remembers
/// which photo it wrote with them (`versions`). So it knows which photo an item
/// stands for without asking the catalog about identity: not by capture date, nor
/// by what an item remembers. Edits may change the capture date.
///
/// These outcomes of decision 0017 are accepted, each where it is checked:
/// - `staysUnderItsName`: a label stays in its place when another photo replaces
///   the one it belongs to, until that one is found elsewhere.
/// - `mayKeepForGood`: if the replaced photo had no fingerprint yet, its label
///   may belong to the replacement from then on.
/// - `mayFollowACopy`: a label can move to a copy with the same name when the
///   original got another capture date in its place.
private final class RandomLibrary: @unchecked Sendable {
    /// What the user wants: this photo has this label.
    private struct Wish: Hashable {
        let photo: Int64
        let label: Label
    }

    private struct File {
        var photo: Int64
        var captureDate: Int64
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
    /// Decides which photos are replaced while they are checked. With numbers of
    /// its own, this leaves the other steps of a seed as they are.
    private var replacementRandom: SplitMix64
    // The share ignores case, so all paths here are lowercase. `spellings` has the
    // last part of each folder and file as the NAS spells it.
    private var files: [String: File] = [:]
    private var folders = ["library/a", "library/b", "library/c"]
    private var spellings: [String: String] = [:]
    // Smaller numbers would give a file the size of another one in the library.
    private var nextNumber: Int64 = 17
    private var wishes: Set<Wish> = []
    /// Every version of a file that was ever written, by its bytes.
    private var versions: [Int64: File] = [:]
    /// The photos that were ever at a path, and the file before the current one.
    private var photosAt: [String: Set<Int64>] = [:]
    private var previousFile: [String: File] = [:]
    /// The bytes at each path that a complete check has seen since they were last
    /// put there. A file that comes back is hashed again.
    private var checkedBytes: [String: Set<Int64>] = [:]
    /// Where another photo took the place of one that a rescan was about to read.
    private var replacedWhileChecked: Set<String> = []
    private var hasInterruptedJob = false

    /// The items at the last look.
    private var known: [Int64: MediaItem] = [:]
    /// The items as the window shows them, which may be out of date.
    private var window: [Int64: MediaItem] = [:]
    /// The photo that the label of an item was given to. More than one only if
    /// decision 0017 accepts that nobody can tell (`mayKeepForGood`).
    private var given: [Int64: Set<Int64>] = [:]

    /// The check of all folders, or what is left of it.
    private var check: ScheduledRescan?
    /// How many times the running action calls back before it is interrupted.
    private var callsUntilEnding = 0

    private(set) var steps: [String] = []
    private(set) var problem: String?
    /// How many labels followed a moved photo, and how many a replaced one.
    private(set) var moves = 0
    private(set) var swaps = 0
    /// How many labels were refused because the window was out of date.
    private(set) var refusals = 0
    /// How many photos were replaced by one of the same size while a rescan was
    /// about to read them, or was reading them.
    private(set) var replacements = 0

    init(seed: UInt64) throws {
        random = SplitMix64(seed: seed)
        replacementRandom = SplitMix64(seed: ~seed)
        library = try MoveLibrary()
        for folder in folders {
            library.nas.addFolders(spelled(folder))
        }
    }

    func run(stepCount: Int) async throws {
        for _ in 0..<3 { addPhoto() }
        try await index(interrupted: false)
        try await rescan(limit: 50_000, interrupted: false)
        for _ in 0..<stepCount where problem == nil {
            try await step()
            look()
            if Int.random(in: 0..<3, using: &random) == 0 { window = known }
        }
    }

    private func step() async throws {
        switch Int.random(in: 0..<42, using: &random) {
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
        case 29...31: try await bringBack()
        case 32...34: transfer(isCopy: false, refill: true)
        case 35: try await index(interrupted: true)
        case 36...38: respell()
        default: edit()
        }
    }

    // MARK: - Files

    private func number() -> Int64 {
        defer { nextNumber += 1 }
        return nextNumber
    }

    private func somePath() -> String {
        let name = ["img_0001.jpg", "img_0002.jpg"].randomElement(using: &random)!
        return folders.randomElement(using: &random)! + "/" + name
    }

    private func someFile() -> String? {
        files.keys.sorted().randomElement(using: &random)
    }

    /// A path as the NAS spells it. Names are uppercase until `respell` changes them.
    private func spelled(_ path: String) -> String {
        let parts = path.split(separator: "/")
        let places = parts.indices.dropFirst().map { parts[...$0].joined(separator: "/") }
        return (["Library"] + places.map { spellings[$0] ?? lastPart(of: $0).uppercased() })
            .joined(separator: "/")
    }

    private func lastPart(of path: String) -> String {
        String(path.split(separator: "/").last!)
    }

    /// Where an item is, for the dictionaries of this class.
    private func place(_ item: MediaItem) -> String {
        item.path.displayPath.lowercased()
    }

    /// Changes only the case of a file's or a folder's name.
    private func respell() {
        let path = Bool.random(using: &random) ? someFile() : folders.randomElement(using: &random)
        guard let path else { return }
        let old = spelled(path)
        let name = lastPart(of: old)
        spellings[path] = name == name.uppercased() ? name.lowercased() : name.uppercased()
        steps.append("rename \(old) to \(spelled(path))")
        library.nas.move(old, to: spelled(path))
    }

    private func someLabeledFile() -> String? {
        known.values
            .filter { $0.colorLabel != nil && files[place($0)] != nil }
            .map(place).sorted().randomElement(using: &random)
    }

    private func put(_ file: File, _ path: String) {
        if let old = files[path], old.bytes != file.bytes { previousFile[path] = old }
        checkedBytes[path]?.remove(file.bytes)
        files[path] = file
        versions[file.bytes] = file
        photosAt[path, default: []].insert(file.photo)
        let digit = Array("0123456789abcdef")[Int(file.bytes % 16)]
        let name = spelled(path)
        library.nas.addFile(
            name,
            size: 100 + file.bytes / 16,
            modified: file.bytes * 1_000 + file.bytes * 37 % 1_000,
            content: digit
        )
        library.nas.setCaptureDate(file.captureDate, of: name)
        library.nas.setUnreadable(name, !file.isReadable)
    }

    private func delete(_ path: String) {
        if let old = files[path] { previousFile[path] = old }
        files[path] = nil
        library.nas.remove(spelled(path))
    }

    private func addPhoto() {
        let path = somePath()
        steps.append("new photo \(nextNumber) at \(path)")
        let new = number()
        put(File(photo: new, captureDate: new, bytes: new), path)
    }

    /// Sometimes puts another photo in the place of one that a rescan reads. Only
    /// one of the same size, because any other size gives it away.
    private func replaceWhileChecked(_ name: String) {
        lock.withLock {
            let path = name.lowercased()
            guard let old = files[path], nextNumber / 16 == old.bytes / 16,
                  Int.random(in: 0..<8, using: &replacementRandom) == 0 else { return }
            let new = number()
            replacements += 1
            steps.append("  new photo \(new) at \(path)")
            replacedWhileChecked.insert(path)
            put(File(photo: new, captureDate: new, bytes: new), path)
        }
    }

    /// Usually takes a labeled photo and keeps its name. `refill` puts another
    /// photo in the old place, as when an inbox is emptied and filled again.
    private func transfer(isCopy: Bool, refill: Bool = false) {
        guard let source = Bool.random(using: &random) ? someLabeledFile() : someFile(),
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
            put(File(photo: new, captureDate: new, bytes: new), source)
        }
    }

    /// Sometimes a copy of the original stays in another folder.
    private func edit() {
        guard let path = Bool.random(using: &random) ? someLabeledFile() : someFile(),
              var file = files[path] else { return }
        let copy = folders.randomElement(using: &random)! + "/" + path.suffix(12)
        if files[copy] == nil, Bool.random(using: &random) {
            steps.append("copy \(path) to \(copy)")
            put(file, copy)
        }
        file.bytes = number()
        if Bool.random(using: &random) { file.captureDate = file.bytes }
        steps.append("edit photo \(file.photo) at \(path), bytes \(file.bytes), date \(file.captureDate)")
        put(file, path)
    }

    /// Either another photo or an edit starts to be written there.
    private func replaceWithUnreadable() {
        guard let path = someFile(), var file = files[path] else { return }
        file.bytes = number()
        if Bool.random(using: &random) {
            file.photo = file.bytes
            file.captureDate = file.bytes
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

    /// The file that was at a path before is there again, while a copy of it
    /// appears in another folder, whose turn comes first.
    private func bringBack() async throws {
        guard let path = previousFile.keys.sorted().filter({ previousFile[$0]?.bytes != files[$0]?.bytes })
            .randomElement(using: &random), let file = previousFile[path],
            folders.contains(String(path.dropLast(13))) else { return }
        steps.append("photo \(file.photo) is back at \(path), bytes \(file.bytes)")
        put(file, path)
        if Bool.random(using: &random) { try await rescanFolder(.folderOpen, String(path.dropLast(13))) }
        let folder = folders.randomElement(using: &random)!
        let copy = folder + "/" + path.suffix(12)
        guard copy != path, files[copy] == nil else { return }
        steps.append("copy \(path) to \(copy)")
        put(file, copy)
        if Bool.random(using: &random) { try await rescanFolder(.scheduled, folder) }
    }

    private func remove() {
        guard let path = someFile() else { return }
        steps.append("delete \(path)")
        delete(path)
    }

    private func renameFolder() {
        let index = Int.random(in: 0..<folders.count, using: &random)
        let old = folders[index]
        let new = "library/f\(number())"
        steps.append("rename \(old) to \(new)")
        folders[index] = new
        library.nas.addFolders(spelled(new))
        for (path, file) in files where path.hasPrefix(old + "/") {
            delete(path)
            put(file, new + path.dropFirst(old.count))
        }
        library.nas.remove(spelled(old))
    }

    // MARK: - The user

    /// Labels a photo that the window shows. The label is for the photo that was
    /// in that file, whatever the catalog has there by now.
    private func label() {
        lock.withLock {
            look()
            if Int.random(in: 0..<4, using: &random) == 0 { window = known }
            guard problem == nil, let id = window.keys.sorted().randomElement(using: &random),
                  let shown = window[id], let seen = version(of: shown), seen.isReadable else {
                return
            }
            let label = ([nil] + Label.allCases.prefix(2).map(Optional.some)).randomElement(using: &random)!
            steps.append("label item \(id) at \(shown.path.displayPath), photo \(seen.photo): \(label?.rawValue ?? "none")")
            do {
                _ = try library.catalog.database.setMediaItemColorLabels([shown], label: label)
            } catch CatalogError.mediaItemMoved, CatalogError.mediaItemNotFound {
                steps.append("  refused")
                refusals += 1
                if let now = known[id], place(now) == place(shown), version(of: now)?.bytes == seen.bytes {
                    problem = "a label for an unchanged photo was refused"
                }
                look()
                window = known
                return
            } catch {
                problem = "labeling failed: \(error)"
                return
            }
            // The user took the old label away, unless another item has it too.
            // For a replaced photo, decision 0017 accepts that its label is gone.
            if let old = known[id]?.colorLabel {
                let photos = given[id] ?? []
                given[id] = nil
                for photo in photos where !isHeld(Wish(photo: photo, label: old)) {
                    wishes.remove(Wish(photo: photo, label: old))
                }
            }
            if let label {
                given[id] = [seen.photo]
                wishes.insert(Wish(photo: seen.photo, label: label))
            }
            known[id] = known[id]?.withColorLabel(label)
            window[id] = shown.withColorLabel(label)
            look()
        }
    }

    /// Whether an item still has this label for this photo.
    private func isHeld(_ wish: Wish) -> Bool {
        known.values.contains { $0.colorLabel == wish.label && given[$0.id]?.contains(wish.photo) == true }
    }

    /// The file that an item describes. Its time says which one the test wrote.
    private func version(of item: MediaItem) -> File? {
        versions[item.modifiedAt / 1_000]
    }

    // MARK: - Rescans and index jobs

    private func rescanFolder(_ policy: RescanPolicy, _ path: String? = nil) async throws {
        let indexed = try library.catalog.database.folders().filter {
            $0.indexState == .indexed && !$0.isMissing && (path == nil || $0.path.displayPath.lowercased() == path)
        }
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
        let isComplete = !interrupted && limit == 50_000 && !hasInterruptedJob && check?.checkedFolderIDs.isEmpty == true
        let indexedFolders = Set(try library.catalog.database.folders()
            .filter { $0.indexState == .indexed && !$0.isMissing }.map { $0.path.displayPath.lowercased() })
        replacedWhileChecked = []
        let isEverythingKnown = await watch(interrupted: interrupted) { [self] in
            var check = lock.withLock { self.check } ?? ScheduledRescan()
            defer { lock.withLock { self.check = check } }
            try await library.indexer.rescanScheduledFolders(&check)
            check = ScheduledRescan()
        }
        // Whatever was there has a fingerprint now, so its label is protected.
        if isComplete, isEverythingKnown {
            for (path, file) in files
            where file.isReadable && !replacedWhileChecked.contains(path) && indexedFolders.contains(String(path.dropLast(13))) {
                checkedBytes[path, default: []].insert(file.bytes)
            }
        }
    }

    private func index(interrupted: Bool) async throws {
        steps.append("index everything")
        await watch(interrupted: interrupted) { [library] in
            // An interrupted job is resumed instead.
            _ = try? queueEverything(library.catalog)
            _ = try await library.indexer.runNextJob()
        }
        hasInterruptedJob = try library.catalog.database.activeIndexJob() != nil
    }

    /// Runs `action`, and lets the user label photos in between. Returns whether it
    /// ended normally, with all lookups answered.
    @discardableResult
    private func watch(interrupted: Bool, _ action: @escaping @Sendable () async throws -> Void) async -> Bool {
        let ending = interrupted ? Ending.allCases.randomElement(using: &random) : nil
        callsUntilEnding = Int.random(in: 1...8, using: &random)
        let labelChance = Int.random(in: 0...3, using: &random)
        // Sometimes one file can't be looked up.
        let unknownPath = Int.random(in: 0..<5, using: &random) == 0 ? somePath() : nil
        if let unknownPath {
            steps.append("  no lookup of \(unknownPath)")
            library.nas.failLookup(of: spelled(unknownPath), .permissionDenied)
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
        library.nas.setAfterReading { [self] in replaceWhileChecked($0) }
        library.nas.setBeforeHash { [self] in
            replaceWhileChecked($0)
            guard between() else { return }
            switch ending {
            case .stop: throw CancellationError()
            case .disconnect: throw ContentHashingError.unavailable
            case .failedWrite, nil: break
            }
        }
        var isComplete = unknownPath == nil
        do {
            try await action()
        } catch {
            isComplete = false
            if !interrupted { steps.append("  ended with \(error)") }
        }
        library.catalog.writer.setBeforeMatch(nil)
        library.catalog.writer.setMediaFailure(nil)
        library.nas.setBeforeMetadata(nil)
        library.nas.setBeforeHash(nil)
        library.nas.setAfterReading(nil)
        if let unknownPath { library.nas.failLookup(of: spelled(unknownPath), nil) }
        return isComplete
    }

    // MARK: - Comparing

    /// Compares the catalog with what the user wants.
    private func look() {
        lock.withLock {
            guard problem == nil else { return }
            do {
                let before = known
                known = Dictionary(uniqueKeysWithValues: try library.allItems().map { ($0.id, $0) })
                let givenBefore = given
                for item in known.values.sorted(by: { $0.id < $1.id }) {
                    try look(at: item, before: before[item.id], allBefore: before, givenBefore: givenBefore)
                }
                given = given.filter { known[$0.key]?.colorLabel != nil }
                for wish in wishes where !isHeld(wish) {
                    problem = "photo \(wish.photo) lost its label \(wish.label)"
                }
            } catch {
                problem = "\(error)"
            }
        }
    }

    private struct WrongPhoto: Error, CustomStringConvertible {
        let description: String
    }

    private func look(
        at item: MediaItem,
        before: MediaItem?,
        allBefore: [Int64: MediaItem],
        givenBefore: [Int64: Set<Int64>]
    ) throws {
        guard let label = item.colorLabel else { return }
        func wrong(_ text: String) -> WrongPhoto {
            WrongPhoto(description: "item \(item.id) \(text), \(label) is for \(given[item.id] ?? []): \(item)")
        }
        guard let file = version(of: item) else { throw wrong("has an unknown file") }
        let path = place(item)

        // A new item that turned out to be this photo hands over its label. It is
        // gone then, or has another place without that label. A folder that turns out
        // to be missing right after that takes the item along.
        let isElsewhere = before.map(place) != path
        let merged = allBefore.values.first {
            $0.id != item.id && place($0) == path && !$0.isMissing
                && $0.colorLabel == label && known[$0.id]?.colorLabel == nil
                && (!item.isMissing || isElsewhere && known[$0.id] == nil)
        }
        let hasOwnLabel = before?.colorLabel == label
        if !hasOwnLabel {
            guard let merged else { throw wrong("got a label that nobody gave it") }
            given[item.id] = givenBefore[merged.id]
        }
        guard var photos = given[item.id], !photos.isEmpty else { throw wrong("has a label for no photo") }
        if hasOwnLabel, let merged {
            let others = givenBefore[merged.id] ?? []
            guard others.contains(file.photo) else { throw wrong("took over a label for \(others)") }
            photos.formUnion(others)
        }

        if hasOwnLabel, let before, place(before) != path {
            // A label may only move to a photo that it was given to.
            guard photos.contains(file.photo) else {
                throw wrong("moved from \(before.path.displayPath) to photo \(file.photo)")
            }
            let old = files[place(before)]
            if !before.isMissing, let old, photos.contains(old.photo) {
                let mayFollowACopy = old.captureDate != file.captureDate
                    && before.path.canonicalName == item.path.canonicalName
                guard mayFollowACopy else {
                    throw wrong("left photo \(old.photo) in \(before.path.displayPath) for a copy")
                }
            }
            if before.isMissing { moves += 1 } else { swaps += 1 }
        } else if !photos.contains(file.photo) {
            let staysUnderItsName = !photos.isDisjoint(with: photosAt[path] ?? [])
            guard staysUnderItsName else { throw wrong("shows photo \(file.photo)") }
            // The file that was replaced just now.
            if let before, let replaced = version(of: before), photos.contains(replaced.photo),
               checkedBytes[path]?.contains(replaced.bytes) != true {
                let mayKeepForGood = file.photo
                photos.insert(mayKeepForGood)
            }
        }
        given[item.id] = photos
    }
}

/// `CHIDORI_RANDOM_SEEDS=3000 just test --filter randomChanges` tries more.
private let seedCount = ProcessInfo.processInfo.environment["CHIDORI_RANDOM_SEEDS"].flatMap(UInt64.init) ?? 150

// Every seed is one fixed series of steps, so a failure can be repeated.
@Test func randomChangesNeverMisplaceOrLoseALabel() async throws {
    let results = try await withThrowingTaskGroup(of: RandomLibrary.self) { group in
        for seed in UInt64(1)...seedCount {
            group.addTask {
                let library = try RandomLibrary(seed: seed)
                try await library.run(stepCount: 70)
                if let problem = library.problem {
                    Issue.record("Seed \(seed): \(problem)\n\(library.steps.joined(separator: "\n"))")
                }
                return library
            }
        }
        return try await group.reduce(into: []) { $0.append($1) }
    }
    print("Followed \(results.reduce(0) { $0 + $1.moves }) moves and \(results.reduce(0) { $0 + $1.swaps }) swaps,",
          "refused \(results.reduce(0) { $0 + $1.refusals }) labels,",
          "replaced \(results.reduce(0) { $0 + $1.replacements }) photos of the same size")
    // Otherwise nothing was tested.
    #expect(results.reduce(0) { $0 + $1.moves } > 40)
    #expect(results.reduce(0) { $0 + $1.swaps } > 20)
    #expect(results.reduce(0) { $0 + $1.refusals } > 20)
    #expect(results.reduce(0) { $0 + $1.replacements } > 20)
}
