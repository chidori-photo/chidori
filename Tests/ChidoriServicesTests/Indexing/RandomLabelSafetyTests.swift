// Covers "Labels never move to a photo I didn't give them to" in
// features/indexing/folder-rescan.feature.
import Foundation
import Testing
import ChidoriDomain
@testable import ChidoriServices
@testable import ChidoriPersistence

/// Does random things to a library and keeps track of which content the user gave
/// which label. After every step, and between the writes of a check, it compares
/// that with the catalog. Quitting at any of these moments leaves what it saw.
///
/// There is one rule without exceptions (decision 0017, section 8): each label is
/// on exactly the content it was given to, and none is lost.
///
/// Every version of a file has its own time, and the test remembers what it wrote
/// with it (`versions`). So it knows which content an item stands for without asking
/// the catalog about identity.
private final class RandomLibrary: @unchecked Sendable {
    /// What the user wants: this content has this label.
    private struct Wish: Hashable {
        let content: Int64
        let label: Label
    }

    private struct File {
        /// Stands for the bytes. Sixteen different ones share each size.
        var content: Int64
        /// Only the time tells two versions with the same bytes apart.
        var time: Int64
        var captureDate: Int64?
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
    /// The item that got a label last.
    private var labeledID: Int64?
    /// How many photos got a fingerprint right after they were labeled.
    private(set) var earlyFingerprints = 0
    // The share ignores case, so all paths here are lowercase. `spellings` has the
    // last part of each folder and file as the NAS spells it.
    private var files: [String: File] = [:]
    private var folders = ["library/a", "library/b", "library/c"]
    private var spellings: [String: String] = [:]
    // Smaller numbers would give a file the size of another one in the library.
    private var nextContent: Int64 = 17
    private var nextTime: Int64 = 100
    /// Every version of a file that was ever written, by its time.
    private var versions: [Int64: File] = [:]
    /// The file that was at each path before the current one.
    private var previousFile: [String: File] = [:]
    /// Files that are still being copied, and what they will be.
    private var copying: [String: File] = [:]

    /// The items at the last look.
    private var known: [Int64: MediaItem] = [:]
    /// The items as the window shows them, which may be out of date.
    private var window: [Int64: MediaItem] = [:]
    /// What the user wants, and how many items may have it: one for each time the
    /// user set it, fewer once two items turned out to be the same photo.
    private var wishes: [Wish: Int] = [:]

    /// The check of all folders, or what is left of it.
    private var check: ScheduledRescan?
    /// How many times the running action calls back before it is interrupted.
    private var callsUntilEnding = 0

    private(set) var steps: [String] = []
    private(set) var problem: String?
    /// How many labels followed a moved photo, and how many went missing with one
    /// that another file replaced.
    private(set) var moves = 0
    private(set) var departures = 0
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
        case 11: startCopying()
        case 12: finishCopying()
        case 13: remove()
        case 14: renameFolder()
        case 15...17:
            label()
            if Int.random(in: 0..<4, using: &random) > 0 { try await readFingerprintOfLabeledItem() }
        case 18: try await rescanFolder(.folderOpen)
        case 19: try await rescanFolder(.scheduled)
        case 20...24: try await rescan(limit: 50_000, interrupted: false)
        case 25: try await rescan(limit: Int.random(in: 1...3, using: &random), interrupted: false)
        case 26, 39: try await rescan(limit: 50_000, interrupted: true)
        case 27...28: try await index(interrupted: false)
        case 29...31: try await bringBack()
        case 32...34: transfer(isCopy: false, refill: true)
        case 35: try await index(interrupted: true)
        case 36...38: respell()
        case 40: touch()
        default: swapNames()
        }
    }

    // MARK: - Files

    private func newPhoto() -> File {
        defer { nextContent += 1 }
        // Cameras repeat dates after a reset, and copies made by an app have none.
        let date = [nextContent, 1, nil].randomElement(using: &random)!
        return File(content: nextContent, time: newTime(), captureDate: date)
    }

    private func newTime() -> Int64 {
        defer { nextTime += 1 }
        return nextTime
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

    private func folder(of path: String) -> String {
        String(path.dropLast(lastPart(of: path).count + 1))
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
        if let old = files[path], old.time != file.time { previousFile[path] = old }
        files[path] = file
        copying[path] = nil
        versions[file.time] = file
        let name = spelled(path)
        library.nas.addFile(
            name,
            size: size(file),
            modified: file.time * 1_000 + file.time * 37 % 1_000,
            content: digit(file)
        )
        library.nas.setCaptureDate(file.captureDate, of: name)
        library.nas.setUnreadable(name, !file.isReadable)
    }

    private func size(_ file: File) -> Int64 { 100 + file.content / 16 }

    private func digit(_ file: File) -> Character {
        Array("0123456789abcdef")[Int(file.content % 16)]
    }

    private func delete(_ path: String) {
        if let old = files[path] { previousFile[path] = old }
        files[path] = nil
        copying[path] = nil
        library.nas.remove(spelled(path))
    }

    private func addPhoto(at path: String? = nil) {
        let path = path ?? somePath()
        let new = newPhoto()
        steps.append("new photo \(new.content) at \(path), date \(new.captureDate ?? 0)")
        put(new, path)
    }

    /// Sometimes puts another photo in the place of one that a check reads. Only one
    /// of the same size, because any other size gives it away. The first one is
    /// deleted or moved to another folder.
    private func replaceWhileChecked(_ name: String) {
        lock.withLock {
            let path = name.lowercased()
            guard let old = files[path], nextContent / 16 == old.content / 16,
                  Int.random(in: 0..<8, using: &replacementRandom) == 0 else { return }
            replacements += 1
            let target = folders.randomElement(using: &replacementRandom)! + "/moved\(nextTime).jpg"
            if Bool.random(using: &replacementRandom) {
                steps.append("  move \(path) to \(target)")
                put(old, target)
            }
            let new = File(content: nextContent, time: newTime(), captureDate: nextContent)
            nextContent += 1
            steps.append("  new photo \(new.content) at \(path)")
            put(new, path)
        }
    }

    /// Usually takes a labeled photo and keeps its name. `refill` puts another
    /// photo in the old place, as when an inbox is emptied and filled again.
    private func transfer(isCopy: Bool, refill: Bool = false) {
        guard let source = Bool.random(using: &random) ? someLabeledFile() : someFile(),
              let file = files[source] else { return }
        let keepsName = Int.random(in: 0..<4, using: &random) > 0
        let target = keepsName
            ? folders.randomElement(using: &random)! + "/" + lastPart(of: source)
            : somePath()
        guard target != source, files[target] == nil || Int.random(in: 0..<4, using: &random) == 0 else { return }
        steps.append("\(isCopy ? "copy" : "move") \(source) to \(target)")
        if !isCopy { delete(source) }
        put(file, target)
        if refill { addPhoto(at: source) }
    }

    /// Two photos of a folder swap their names.
    private func swapNames() {
        guard let first = Bool.random(using: &random) ? someLabeledFile() : someFile(),
              let second = files.keys.sorted().filter({ $0 != first }).randomElement(using: &random),
              let file = files[first], let other = files[second] else { return }
        steps.append("swap \(first) and \(second)")
        put(other, first)
        put(file, second)
    }

    /// Other software writes the file again. The capture date stays.
    private func edit() {
        guard let path = Bool.random(using: &random) ? someLabeledFile() : someFile(),
              var file = files[path] else { return }
        steps.append("edit photo \(file.content) at \(path), now \(nextContent)")
        file.content = nextContent
        nextContent += 1
        file.time = newTime()
        put(file, path)
    }

    /// Changes only the time of a file.
    private func touch() {
        guard let path = Bool.random(using: &random) ? someLabeledFile() : someFile(),
              var file = files[path] else { return }
        file.time = newTime()
        steps.append("touch photo \(file.content) at \(path)")
        put(file, path)
    }

    /// A photo starts to be written somewhere, usually one that is moved there.
    private func startCopying() {
        let path = somePath()
        var final = newPhoto()
        if let source = someLabeledFile(), source != path, let file = files[source] {
            final = file
            if Bool.random(using: &random) { delete(source) }
        }
        var part = newPhoto()
        part.isReadable = false
        steps.append("photo \(final.content) is copied to \(path), as \(part.content) so far")
        put(part, path)
        copying[path] = final
    }

    private func finishCopying() {
        for (path, final) in copying.sorted(by: { $0.key < $1.key }) {
            steps.append("photo \(final.content) is complete at \(path)")
            put(final, path)
        }
    }

    /// The file that was at a path before is there again, while a copy of it
    /// appears in another folder, whose turn comes first.
    private func bringBack() async throws {
        guard let path = previousFile.keys.sorted().filter({ previousFile[$0]?.time != files[$0]?.time })
            .randomElement(using: &random), let file = previousFile[path],
            folders.contains(folder(of: path)) else { return }
        steps.append("photo \(file.content) is back at \(path)")
        put(file, path)
        if Bool.random(using: &random) { try await rescanFolder(.folderOpen, folder(of: path)) }
        let folder = folders.randomElement(using: &random)!
        let copy = folder + "/" + lastPart(of: path)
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
        let new = "library/f\(newTime())"
        steps.append("rename \(old) to \(new)")
        folders[index] = new
        library.nas.addFolders(spelled(new))
        for (path, file) in files where path.hasPrefix(old + "/") {
            let final = copying[path]
            delete(path)
            put(file, new + path.dropFirst(old.count))
            copying[new + path.dropFirst(old.count)] = final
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
                  let shown = window[id], let seen = version(of: shown) else {
                return
            }
            let label = ([nil] + Label.allCases.prefix(2).map(Optional.some)).randomElement(using: &random)!
            steps.append("label item \(id) at \(shown.path.displayPath), photo \(seen.content): \(label?.rawValue ?? "none")")
            do {
                _ = try library.catalog.database.setMediaItemColorLabels([shown], label: label)
            } catch CatalogError.mediaItemMoved, CatalogError.mediaItemNotFound {
                steps.append("  refused")
                refusals += 1
                if let now = known[id], place(now) == place(shown), version(of: now)?.time == seen.time {
                    problem = "a label for an unchanged photo was refused"
                }
                look()
                window = known
                return
            } catch {
                problem = "labeling failed: \(error)"
                return
            }
            if let old = known[id]?.colorLabel {
                let count = (wishes[Wish(content: seen.content, label: old)] ?? 0) - 1
                wishes[Wish(content: seen.content, label: old)] = count > 0 ? count : nil
            }
            if let label {
                wishes[Wish(content: seen.content, label: label), default: 0] += 1
            }
            if label != nil { labeledID = id }
            known[id] = known[id]?.withColorLabel(label)
            window[id] = shown.withColorLabel(label)
            look()
        }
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

    /// What the app does after a label. The photo can be replaced meanwhile.
    private func readFingerprintOfLabeledItem() async throws {
        guard let id = labeledID else { return }
        func hasFingerprint() throws -> Bool {
            try library.catalog.database.mediaItems(ids: [id]).first?.contentFingerprint != nil
        }
        let hadOne = try hasFingerprint()
        steps.append("read the fingerprint of item \(id)")
        await watch(interrupted: false) { [library] in
            await library.indexer.readFingerprints(ofItems: [id])
            await library.indexer.waitForFingerprints()
        }
        if try !hadOne && hasFingerprint() { earlyFingerprints += 1 }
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
        library.nas.setBeforeMetadata { [self] in
            replaceWhileChecked($0)
            _ = between()
        }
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
        do {
            try await action()
        } catch {
            if !interrupted { steps.append("  ended with \(error)") }
        }
        library.catalog.writer.setBeforeMatch(nil)
        library.catalog.writer.setMediaFailure(nil)
        library.nas.setBeforeMetadata(nil)
        library.nas.setBeforeHash(nil)
        library.nas.setAfterReading(nil)
        if let unknownPath { library.nas.failLookup(of: spelled(unknownPath), nil) }
    }

    // MARK: - Comparing

    /// Compares the catalog with what the user wants.
    private func look() {
        lock.withLock {
            guard problem == nil else { return }
            do {
                let before = known
                // The photo in Other is only there for connection checks.
                known = Dictionary(uniqueKeysWithValues: try library.allItems()
                    .filter { !place($0).hasPrefix("library/other/") }.map { ($0.id, $0) })
                var found: [Wish: Int] = [:]
                for item in known.values {
                    guard let file = version(of: item), item.fileSize == size(file) else {
                        problem = "unknown file: \(item)"
                        return
                    }
                    if let hash = item.contentFingerprint,
                       hash != (try fingerprint(digit(file), size: size(file))) {
                        problem = "another photo's fingerprint: \(item)"
                    }
                    guard let label = item.colorLabel else { continue }
                    found[Wish(content: file.content, label: label), default: 0] += 1
                    if let old = before[item.id], place(old) != place(item) { moves += 1 }
                    if before[item.id]?.isMissing == false, item.isMissing, files[place(item)] != nil {
                        departures += 1
                    }
                }
                for (wish, count) in found where count > wishes[wish] ?? 0 {
                    problem = "photo \(wish.content) got the label \(wish.label), which nobody gave it"
                }
                for wish in wishes.keys where found[wish] == nil {
                    problem = "photo \(wish.content) lost its label \(wish.label)"
                }
                wishes = found
            } catch {
                problem = "\(error)"
            }
        }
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
    print("Followed \(results.reduce(0) { $0 + $1.moves }) moves, kept \(results.reduce(0) { $0 + $1.departures }) labels with replaced photos,",
          "refused \(results.reduce(0) { $0 + $1.refusals }) labels,",
          "replaced \(results.reduce(0) { $0 + $1.replacements }) photos of the same size,",
          "read \(results.reduce(0) { $0 + $1.earlyFingerprints }) photos right after labeling them")
    // Otherwise nothing was tested.
    #expect(results.reduce(0) { $0 + $1.moves } > 40)
    #expect(results.reduce(0) { $0 + $1.departures } > 40)
    #expect(results.reduce(0) { $0 + $1.refusals } > 20)
    #expect(results.reduce(0) { $0 + $1.replacements } > 20)
    #expect(results.reduce(0) { $0 + $1.earlyFingerprints } > 10)
}
