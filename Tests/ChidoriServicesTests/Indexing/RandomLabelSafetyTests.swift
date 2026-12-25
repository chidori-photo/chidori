// Covers "Labels and keywords never move to a photo I didn't give them to" in
// features/indexing/folder-rescan.feature, twins in features/labeling/labels-and-moves.feature,
// features/labeling/undo.feature
// and features/labeling/edit-keywords.feature.
import Foundation
import GRDB
import Testing
import ChidoriDomain
@testable import ChidoriServices
@testable import ChidoriPersistence

/// Does random things to a library and keeps track of which content the user gave
/// which label and keywords. After every step, and between the writes of a check, it compares
/// that with the catalog. Quitting at any of these moments leaves what it saw.
///
/// There is one rule without exceptions (decision 0017, section 8): each label and
/// keyword is on exactly the content it was given to, and none is lost.
///
/// Every version of a file has its own time, and the test remembers what it wrote
/// with it (`versions`). So it knows which content an item stands for without asking
/// the catalog about identity. Only twins share a time, and then the fingerprint tells which
/// one an item stands for.
///
/// Nothing in a listing shows that twins changed places. So their labels may be in the wrong
/// place until a check of all folders ends, and after that they mustn't be (`expectInPlace`).
/// What the user gives to a twin is for the file in its place, whatever the catalog has there.
/// Until chidori has read that file, the item can have marks for two photos (`Unread`).
private final class RandomLibrary: @unchecked Sendable {
    /// What the user gives to photos.
    private enum Mark: Hashable {
        case label(Label)
        case keyword(Int64)
    }

    /// What the user wants: this content has this mark.
    private struct Wish: Hashable {
        let content: Int64
        let mark: Mark
    }

    private struct File {
        /// Stands for the bytes. Sixteen different ones share each size.
        var content: Int64
        /// Only the time tells two versions with the same bytes apart.
        var time: Int64
        var captureDate: Int64?
        var isReadable = true
        /// Whether its time is half a second away from that of its twins.
        var isShifted = false
    }

    /// What one change did to one photo, as far as the user knows.
    private struct ChangedPhoto {
        enum Change: Equatable {
            case label(from: Label?, to: Label?)
            /// By the keyword's ID, which must stay the same for good.
            case keyword(Int64, isAdded: Bool)
        }

        let itemID: Int64
        /// The photo that the user saw. Its time says which file it was in.
        let file: File
        let change: Change
    }

    /// One change that the user can undo. The test keeps its own list of them.
    private struct Step {
        let number: Int
        /// One for each keyword that a photo got or lost, those of one photo together.
        let photos: [ChangedPhoto]
        /// When the user made it, also if it is an undo or redo of that (`changeCount`).
        var time = 0
        /// The keywords that the change created or deleted, each after its parent.
        var created: [Keyword] = []
        var deleted: [Keyword] = []

        var isEmpty: Bool { photos.isEmpty && created.isEmpty && deleted.isEmpty }
    }

    /// The label and the keywords of one item.
    private struct Marks: Equatable {
        var label: Label?
        var keywords: Set<Int64> = []
    }

    /// Something that gave marks to an item or took them away. The marks of an item follow
    /// from all of its events in their order, without those that are undone. So the test
    /// never asks what the catalog has, or what undo should do about it.
    private struct Event {
        enum Kind {
            /// A change with the number of its step.
            case change(ChangedPhoto.Change, step: Int)
            /// The item is the same photo as another one, which had these marks, or has its
            /// place now.
            case match(Marks)
            /// The item doesn't have these anymore, because they are for another photo.
            case lost(Marks)
        }

        let kind: Kind
        var isUndone = false
    }

    /// The user gave something to a twin, and its file wasn't read since.
    private struct Unread {
        /// The photo that the catalog had there, or nil if it was never read.
        let known: Int64?
        /// The photo that was in the file.
        let seen: Int64
        /// The numbers of the first change (`changeCount` and `stepCount`).
        let firstChange: Int
        let firstStep: Int
        /// Another photo was in the place before the file was read, or the catalog knows of no
        /// twin. Then nobody can tell which one the user saw, and the marks may be with either.
        var isUnclear = false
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
    /// The same for what the user does with keywords.
    private var keywordRandom: SplitMix64
    /// The same for undoing and redoing.
    private var undoRandom: SplitMix64
    /// The same for deleting keywords.
    private var deletionRandom: SplitMix64
    /// The same for `markMovedPhoto`.
    private var moveRandom: SplitMix64
    /// The same for twins.
    private var twinRandom: SplitMix64
    /// The item that got a label or keyword last.
    private var markedID: Int64?
    /// How many photos got a fingerprint right after they got a label or keyword.
    private(set) var earlyFingerprints = 0
    // The share ignores case, so all paths here are lowercase. `spellings` has the
    // last part of each folder and file as the NAS spells it.
    private var files: [String: File] = [:]
    // One is a level deeper. An index job reads it before the two that were found earlier.
    private var folders = ["library/a/x", "library/b", "library/c"]
    private var spellings: [String: String] = [:]
    // Smaller numbers would give a file the size of another one in the library.
    private var nextContent: Int64 = 17
    private var nextTime: Int64 = 100
    /// Every version of a file that was ever written, by its time.
    private var versions: [Int64: [File]] = [:]
    /// The file that was at each path before the current one.
    private var previousFile: [String: File] = [:]
    /// Files that are still being copied, and what they will be.
    private var copying: [String: File] = [:]

    /// Whether the test expects something else than at the last look. Setting any of the
    /// properties below that says what it expects sets this too, so none can be forgotten.
    private var expectsChange = true
    /// How many rows had been written to the catalog at the last look.
    private var writesSeen = 0
    /// The items at the last look.
    private var known: [Int64: MediaItem] = [:] { didSet { expectsChange = true } }
    /// The IDs of each item's keywords at the last look.
    private var knownKeywords: [Int64: Set<Int64>] = [:] { didSet { expectsChange = true } }
    /// The keywords that there must be, by ID, and the newest ID.
    private var keywords: [Int64: Keyword] = [:] { didSet { expectsChange = true } }
    private var newestKeywordID: Int64 = 0
    /// The items as the window shows them, which may be out of date.
    private var window: [Int64: MediaItem] = [:]
    /// What the user wants, and how many items may have it: one for each time the
    /// user set it, fewer once two items turned out to be the same photo.
    private var wishes: [Wish: Int] = [:] { didSet { expectsChange = true } }

    /// What the app remembers for undo, and what it has to remember. All steps are kept,
    /// because the limit has a test of its own.
    private var history = UndoHistory(maxSteps: .max, maxPhotos: .max)
    private var events: [Int64: [Event]] = [:] { didSet { expectsChange = true } }
    private var stepCount = 0
    /// How many changes, undos and redos there were.
    private var changeCount = 0
    /// The last change of each item (`changeCount`).
    private var lastChanges: [Int64: Int] = [:]
    private var unread: [Int64: Unread] = [:] { didSet { expectsChange = true } }
    /// The changes to an item that were for another photo than it has now, by their time.
    private var forOtherPhotos: [Int64: [ClosedRange<Int>]] = [:]
    /// Items about which nobody can tell which changes were for them.
    private var unclearIDs: Set<Int64> = []
    /// Items that lost marks to a new one in their place.
    private var splitIDs: Set<Int64> = []
    private var undoSteps: [Step] = []
    private var redoSteps: [Step] = []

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
    /// The same for keywords.
    private(set) var keywordMoves = 0
    private(set) var keywordDepartures = 0
    private(set) var keywordRefusals = 0
    /// Files that got no keyword because they couldn't be decoded.
    private(set) var filesLeftOut = 0
    /// How many items got keywords from a new item that a match removed, although
    /// they had some already.
    private(set) var combinations = 0
    /// How many matches the catalog refused, nearly always because of two labels.
    var refusedMatches: Int { library.catalog.writer.refusedMatches }
    /// How many photos were replaced by one of the same size while a rescan was
    /// about to read them, or was reading them.
    private(set) var replacements = 0
    /// How many photos got back what they had, by undo and by redo, how many of them
    /// were missing or in another place by then, and how many were left out.
    private(set) var undonePhotos = 0
    private(set) var redonePhotos = 0
    private(set) var undoneElsewhere = 0
    private(set) var leftOutPhotos = 0
    /// How many of these kept something that the user gave to another item, which a
    /// match has removed since.
    private(set) var keptFromMatches = 0
    /// How many new keywords an undo deleted, and how many it kept for other photos.
    private(set) var undoneKeywords = 0
    private(set) var keptKeywords = 0
    /// How many photos lost a keyword because it was deleted, how many got it back, and
    /// how many deleted keywords came back with a number, because their name was taken.
    private(set) var deletedLinks = 0
    private(set) var restoredLinks = 0
    private(set) var numberedKeywords = 0
    /// How many files a twin replaced, and how many of them had a label or keywords.
    private(set) var twinChanges = 0
    private(set) var markedTwinChanges = 0
    /// How many labels and keywords of photos with twins were compared with the files in
    /// their places after a check.
    private(set) var twinsInPlace = 0
    /// How many items took the photo that the user saw in their place, and how many left it to
    /// a new item because they had something before.
    private(set) var takenPhotos = 0
    private(set) var splitItems = 0
    /// How many photos were left out by undo because the change was for another one.
    private(set) var undoneForOthers = 0

    init(seed: UInt64) throws {
        random = SplitMix64(seed: seed)
        replacementRandom = SplitMix64(seed: ~seed)
        keywordRandom = SplitMix64(seed: seed &+ 1_000_000)
        undoRandom = SplitMix64(seed: seed &+ 2_000_000)
        deletionRandom = SplitMix64(seed: seed &+ 3_000_000)
        moveRandom = SplitMix64(seed: seed &+ 4_000_000)
        twinRandom = SplitMix64(seed: seed &+ 5_000_000)
        library = try MoveLibrary()
        library.nas.addFolders(spelled("library/a"))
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
            if Int.random(in: 0..<3, using: &keywordRandom) == 0 { changeKeyword() }
            if Int.random(in: 0..<2, using: &keywordRandom) == 0 { markFoundPhoto() }
            if Int.random(in: 0..<25, using: &deletionRandom) == 0 { deleteKeyword() }
            if Int.random(in: 0..<30, using: &moveRandom) == 0 { try await markMovedPhoto() }
            if Int.random(in: 0..<20, using: &twinRandom) == 0 { try await addTwins() }
            if Int.random(in: 0..<4, using: &twinRandom) == 0 { changePlacesOfTwins() }
            if Int.random(in: 0..<4, using: &twinRandom) == 0 { try await markTwin() }
            if Int.random(in: 0..<6, using: &undoRandom) == 0 { undoAndRedo() }
            if Int.random(in: 0..<25, using: &undoRandom) == 0 { quit() }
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
            if Int.random(in: 0..<4, using: &random) > 0 { try await readFingerprintOfMarkedItem() }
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

    /// The place of a photo with a label or keywords.
    private func someMarkedFile() -> String? {
        known.values
            .filter { $0.isAnnotated && files[place($0)] != nil }
            .map(place).sorted().randomElement(using: &random)
    }

    /// Another file is in a place now, or none. If the user marked the one before and nobody has
    /// read it, that is unclear for good.
    private func placeChanged(_ path: String, to file: File?) {
        for (id, item) in known where place(item) == path {
            guard let seen = unread[id]?.seen else { continue }
            if file?.content != seen || file?.time != item.modifiedAt / 1_000 { unread[id]?.isUnclear = true }
        }
    }

    private func put(_ file: File, _ path: String) {
        placeChanged(path, to: file)
        if let old = files[path], !isSame(old, file) { previousFile[path] = old }
        files[path] = file
        copying[path] = nil
        if !versions[file.time, default: []].contains(where: { $0.content == file.content }) {
            versions[file.time, default: []].append(file)
        }
        let name = spelled(path)
        library.nas.addFile(
            name,
            size: size(file),
            modified: file.time * 1_000 + (file.time * 37 + (file.isShifted ? 500 : 0)) % 1_000,
            content: digit(file)
        )
        library.nas.setCaptureDate(file.captureDate, of: name)
        library.nas.setUnreadable(name, !file.isReadable)
    }

    /// Whether two files are the same version with the same bytes.
    private func isSame(_ file: File?, _ other: File?) -> Bool {
        file?.time == other?.time && file?.content == other?.content
    }

    private func size(_ file: File) -> Int64 { 100 + file.content / 16 }

    private func digit(_ file: File) -> Character {
        Array("0123456789abcdef")[Int(file.content % 16)]
    }

    private func delete(_ path: String) {
        placeChanged(path, to: nil)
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

    // MARK: - Twins

    /// Adds two or three new photos with the same size and time, and usually has them read.
    private func addTwins() async throws {
        let count = Int64(Int.random(in: 2...3, using: &twinRandom))
        // Photos have the same size if their numbers have the same sixteenth part.
        if nextContent % 16 > 16 - count { nextContent += 16 - nextContent % 16 }
        let time = newTime()
        let isShifted = Int.random(in: 0..<4, using: &twinRandom) == 0
        // None of them may be in the catalog before all are here. Then the test would take
        // it for the only one with this time.
        var twins: [(path: String, file: File)] = []
        for number in 0..<count {
            let folder = folders.randomElement(using: &twinRandom)!
            let file = File(content: nextContent, time: time, isShifted: isShifted && number == 0)
            nextContent += 1
            versions[time, default: []].append(file)
            twins.append(("\(folder)/twin\(time)_\(number).jpg", file))
        }
        for (path, file) in twins {
            steps.append("new twin \(file.content) at \(path)")
            put(file, path)
        }
        if Int.random(in: 0..<4, using: &twinRandom) > 0 {
            try await index(interrupted: false)
            try await rescan(limit: 50_000, interrupted: false)
        }
    }

    /// Lets twins swap their places, or one of them take the place of another one, or all of
    /// them the next one's.
    private func changePlacesOfTwins() {
        let places = Dictionary(grouping: files.keys.sorted(), by: { files[$0]!.time })
            .filter { versions[$0.key, default: []].count > 1 && $0.value.count > 1 }
        guard let time = places.keys.sorted().randomElement(using: &twinRandom), let all = places[time] else { return }
        let paths = Array(all.shuffled(using: &twinRandom).prefix(Int.random(in: 2...3, using: &twinRandom)))
        let moved = paths.map { files[$0]! }
        twinChanges += paths.count
        markedTwinChanges += known.values.count { $0.isAnnotated && !$0.isMissing && paths.contains(place($0)) }
        if Int.random(in: 0..<4, using: &twinRandom) == 0 {
            steps.append("twin \(paths[0]) takes the place of \(paths[1])")
            delete(paths[0])
            put(moved[0], paths[1])
        } else {
            steps.append("twins \(paths) each take the place of the next one")
            for (index, file) in moved.enumerated() { put(file, paths[(index + 1) % paths.count]) }
        }
    }

    /// Labels a twin or changes its keywords, as the catalog has it now. Often one in whose
    /// place another one is, unnoticed. Usually its file is read then, sometimes after an undo.
    private func markTwin() async throws {
        lock.withLock {
            look()
            let twins = known.values.filter { !$0.isMissing && isTwin($0) }
            let moved = twins.filter { item in
                photoSeen(item).map { $0.content != version(of: item)?.content } ?? false
            }
            let some = !moved.isEmpty && Int.random(in: 0..<4, using: &twinRandom) > 0 ? moved : twins
            guard problem == nil, let id = some.map(\.id).sorted().randomElement(using: &twinRandom) else { return }
            for _ in 0..<Int.random(in: 1...2, using: &twinRandom) {
                window[id] = known[id]
                if Bool.random(using: &twinRandom) { label(id) } else { changeKeyword(id) }
            }
        }
        if Int.random(in: 0..<4, using: &twinRandom) == 0 { undoAndRedo() }
        if Int.random(in: 0..<3, using: &twinRandom) > 0 { try await readFingerprintOfMarkedItem() }
    }

    private func isTwin(_ item: MediaItem) -> Bool { versions[item.modifiedAt / 1_000, default: []].count > 1 }

    /// The photo that the user means who gives an item something: the one in its file, as the
    /// large photo shows it. If there is none, it is the one that chidori knows, also if the
    /// window is behind.
    private func photoSeen(_ item: MediaItem) -> File? {
        guard known[item.id]?.isMissing == false, let file = files[place(item)],
              file.time == item.modifiedAt / 1_000, size(file) == item.fileSize else {
            return version(of: known[item.id].flatMap { $0.modifiedAt / 1_000 == item.modifiedAt / 1_000 ? $0 : nil } ?? item)
        }
        return file
    }

    /// Whether another item may stand for another photo with the same size and time.
    private func hasTwin(_ item: MediaItem, among items: some Collection<MediaItem>) -> Bool {
        items.contains { other in
            other.id != item.id && other.modifiedAt / 1_000 == item.modifiedAt / 1_000
                && other.contentFingerprint != item.contentFingerprint
        }
    }

    /// After a check of all folders, no label or keyword is where a twin of its photo is.
    /// - Parameters:
    ///   - before: The items with a label or keywords, a fingerprint and a twin when
    ///     the check began.
    ///   - changesBefore: How many changes there were then.
    private func expectInPlace(_ before: Set<Int64>, changesBefore: Int) {
        look()
        for id in before {
            guard problem == nil, let item = known[id], item.isAnnotated, !item.isMissing else { continue }
            // What the user does while the check reads a photo is left to the read right after that.
            guard lastChanges[id, default: 0] <= changesBefore else { continue }
            twinsInPlace += 1
            if unread[id] != nil, item.unreadChange != nil {
                problem = "item \(id) wasn't read, although it got something before the check"
            }
            if files[place(item)]?.content != version(of: item)?.content {
                problem = "item \(id) is still at \(place(item)), where another photo is"
            }
        }
    }

    // MARK: - More about files

    /// Sometimes puts another photo in the place of one that a check reads. Only one
    /// of the same size, because any other size gives it away. The first one is
    /// deleted or moved to another folder.
    private func replaceWhileChecked(_ name: String) {
        lock.withLock {
            let path = name.lowercased()
            if Int.random(in: 0..<40, using: &twinRandom) == 0 { changePlacesOfTwins() }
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

    /// Usually takes a photo with a label or keywords and keeps its name. `refill` puts another
    /// photo in the old place, as when an inbox is emptied and filled again.
    private func transfer(isCopy: Bool, refill: Bool = false) {
        guard let source = Bool.random(using: &random) ? someMarkedFile() : someFile(),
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
        guard let first = Bool.random(using: &random) ? someMarkedFile() : someFile(),
              let second = files.keys.sorted().filter({ $0 != first }).randomElement(using: &random),
              let file = files[first], let other = files[second] else { return }
        steps.append("swap \(first) and \(second)")
        put(other, first)
        put(file, second)
    }

    /// Other software writes the file again. The capture date stays.
    private func edit() {
        guard let path = Bool.random(using: &random) ? someMarkedFile() : someFile(),
              var file = files[path] else { return }
        steps.append("edit photo \(file.content) at \(path), now \(nextContent)")
        file.content = nextContent
        nextContent += 1
        file.time = newTime()
        put(file, path)
    }

    /// Changes only the time of a file.
    private func touch() {
        guard let path = Bool.random(using: &random) ? someMarkedFile() : someFile(),
              var file = files[path] else { return }
        file.time = newTime()
        steps.append("touch photo \(file.content) at \(path)")
        put(file, path)
    }

    /// A photo starts to be written somewhere, usually one that is moved there.
    private func startCopying() {
        let path = somePath()
        var final = newPhoto()
        if let source = someMarkedFile(), source != path, let file = files[source] {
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
        guard let path = previousFile.keys.sorted().filter({ !isSame(previousFile[$0], files[$0]) })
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
        // A renamed folder is found last, but index jobs read every other one first and
        // the rest last. So the new place of a photo is read before and after its old one.
        let time = newTime()
        let new = "library/\(time.isMultiple(of: 2) ? "0" : "f")\(time)"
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
    /// - Parameter chosen: The item to label from the window as it is, or nil for any.
    private func label(_ chosen: Int64? = nil) {
        lock.withLock {
            look()
            if chosen == nil, Int.random(in: 0..<4, using: &random) == 0 { window = known }
            guard problem == nil, let id = chosen ?? window.keys.sorted().randomElement(using: &random),
                  let shown = window[id], let seen = photoSeen(shown) else {
                return
            }
            let label = ([nil] + Label.allCases.prefix(2).map(Optional.some)).randomElement(using: &random)!
            steps.append("label item \(id) at \(shown.path.displayPath), photo \(seen.content): \(label?.rawValue ?? "none")")
            do {
                let change = try library.catalog.database.setMediaItemColorLabels([shown], label: label).change
                history.record(label.map(UndoHistory.Action.setLabel) ?? .removeLabel, .colorLabels(change))
            } catch CatalogError.mediaItemMoved, CatalogError.mediaItemNotFound {
                steps.append("  refused")
                refusals += 1
                if let now = known[id], place(now) == place(shown), version(of: now)?.time == seen.time {
                    problem = "a label for an unchanged photo was refused"
                }
                look()
                if chosen == nil { window = known }
                return
            } catch {
                problem = "labeling failed: \(error)"
                return
            }
            let old = marks(ofItem: id).label
            if old != label {
                if label != nil { startUnread(id, seen) }
                remember([ChangedPhoto(itemID: id, file: seen, change: .label(from: old, to: label))])
            }
            if label != nil { markedID = id }
            window[id] = shown.withColorLabel(label)
            look()
        }
    }

    /// The user gives something to an item. Only twins can be other photos than the catalog
    /// thinks. Call it before the change is remembered.
    private func startUnread(_ id: Int64, _ seen: File) {
        guard let item = known[id], !item.isMissing, isTwin(item) else { return }
        if let old = unread[id] {
            if old.seen != seen.content { unread[id]?.isUnclear = true }
        } else {
            unread[id] = Unread(
                known: version(of: item)?.content, seen: seen.content,
                firstChange: changeCount + 1, firstStep: stepCount + 1
            )
        }
    }

    private func wishes(_ content: Int64?, _ marks: Marks) -> [Wish] {
        guard let content else { return [] }
        return marks.keywords.map { Wish(content: content, mark: .keyword($0)) }
            + (marks.label.map { [Wish(content: content, mark: .label($0))] } ?? [])
    }

    /// The photos that the marks of an item are for.
    private func wishes(ofItem id: Int64) -> [Wish] {
        guard let unread = unread[id] else {
            return wishes(known[id].flatMap(version)?.content, marks(ofItem: id))
        }
        guard let photo = unread.known, photo != unread.seen else {
            return wishes(unread.seen, marks(ofItem: id))
        }
        let (first, seen) = owners(ofItem: id, since: unread.firstStep)
        return wishes(photo, first) + wishes(unread.seen, seen)
    }

    /// Each mark belongs to the photo that the user saw when they gave it. So the marks from
    /// `firstStep` on are for the one in the file, and all others for the one before. That keeps
    /// a label that was replaced, unless the user took the new one away too.
    private func owners(ofItem id: Int64, since firstStep: Int) -> (first: Marks, seen: Marks) {
        var (first, seen) = (Marks(), Marks())
        for event in events[id] ?? [] where !event.isUndone {
            switch event.kind {
            case .change(.label(_, to: nil), _): (first.label, seen.label) = (nil, nil)
            case .change(.label(_, let label), let step):
                if step >= firstStep { seen.label = label } else { first.label = label }
            case .change(.keyword(let id, isAdded: true), let step):
                if step >= firstStep { seen.keywords.insert(id) } else { first.keywords.insert(id) }
            case .change(.keyword(let id, isAdded: false), _):
                first.keywords.remove(id)
                seen.keywords.remove(id)
            case .match(let other):
                if seen.label == nil { first.label = other.label ?? first.label }
                first.keywords.formUnion(other.keywords.subtracting(seen.keywords))
            case .lost(let other):
                if first.label == other.label { first.label = nil }
                first.keywords.subtract(other.keywords)
            }
        }
        return (first, seen)
    }

    private func change(_ wish: Wish, by difference: Int) {
        let count = (wishes[wish] ?? 0) + difference
        wishes[wish] = count > 0 ? count : nil
    }

    /// Works out what an item has from what happened to it.
    private func marks(ofItem id: Int64) -> Marks {
        var marks = Marks()
        for event in events[id] ?? [] where !event.isUndone {
            switch event.kind {
            case .change(.label(_, let label), _): marks.label = label
            case .change(.keyword(let id, true), _): marks.keywords.insert(id)
            case .change(.keyword(let id, false), _): marks.keywords.remove(id)
            case .match(let other):
                marks.label = other.label ?? marks.label
                marks.keywords.formUnion(other.keywords)
            case .lost(let other):
                if other.label == marks.label { marks.label = nil }
                marks.keywords.subtract(other.keywords)
            }
        }
        return marks
    }

    /// Remembers a change of the user's. It ends redo.
    private func remember(_ photos: [ChangedPhoto], created: [Keyword] = [], deleted: [Keyword] = []) {
        stepCount += 1
        changeCount += 1
        let step = Step(number: stepCount, photos: photos, time: changeCount, created: created, deleted: deleted)
        guard !step.isEmpty else { return }
        undoSteps.append(step)
        redoSteps = []
        for photo in photos {
            _ = expect(photo) {
                events[photo.itemID, default: []].append(Event(kind: .change(photo.change, step: step.number)))
            }
        }
    }

    /// Changes the events of an item, and with them what the user wants and what the last
    /// look saw. Returns whether the item has other marks now.
    private func expect(_ photo: ChangedPhoto, _ changeEvents: () -> Void) -> Bool {
        let id = photo.itemID
        lastChanges[id] = changeCount
        let old = marks(ofItem: id)
        for wish in wishes(ofItem: id) { change(wish, by: -1) }
        changeEvents()
        let new = marks(ofItem: id)
        for wish in wishes(ofItem: id) { change(wish, by: 1) }
        known[id] = known[id]?.withColorLabel(new.label)
        knownKeywords[id] = new.keywords
        return old != new
    }

    /// chidori forgets what can be undone. What the user gave before stays for good.
    private func quit() {
        lock.withLock {
            steps.append("quit")
            history = UndoHistory(maxSteps: .max, maxPhotos: .max)
            undoSteps = []
            redoSteps = []
        }
    }

    /// Undoes up to three changes, and usually redoes some of them.
    private func undoAndRedo() {
        lock.withLock {
            for _ in 0..<Int.random(in: 1...3, using: &undoRandom) { takeBack(isRedo: false) }
            for _ in 0..<Int.random(in: 0...3, using: &undoRandom) { takeBack(isRedo: true) }
        }
    }

    /// Undoes or redoes one step. Afterwards, `look` compares every item with what all
    /// other events have given it. A photo with another file by now is left out, and so is
    /// one that has something else than the step wants, because a match brought it.
    private func takeBack(isRedo: Bool) {
        look()
        // An item without a label can stand for several files one after the other. The last one
        // may look like the first and be its twin. The catalog can't tell before it is read, and
        // undo compares only size and time. So nothing is undone then.
        let isUnclear = (isRedo ? redoSteps : undoSteps).last?.photos.contains { photo in
            unclearIDs.contains(photo.itemID) || known[photo.itemID].map { item in
                item.modifiedAt / 1_000 == photo.file.time && version(of: item)?.content != photo.file.content
                    // While it is unread, it has the marks of both.
                    && unread[item.id] == nil
                    && !wasForOther(item.id, (isRedo ? redoSteps : undoSteps).last)
            } ?? false
        } ?? false
        guard problem == nil, !isUnclear else { return }
        let step = isRedo ? redoSteps.popLast() : undoSteps.popLast()
        steps.append("\(isRedo ? "redo" : "undo") for items \(step?.photos.map(\.itemID) ?? [])")
        let result: UndoHistory.Result?
        do {
            let database = library.catalog.database
            result = try isRedo ? history.redo(database.undo) : history.undo(database.undo)
        } catch {
            problem = "undoing failed: \(error)"
            return
        }
        guard let step, let result else {
            if step != nil || result != nil { problem = "there was another number of steps to undo" }
            return
        }
        // Each time belongs to one version of a file that the test wrote.
        let sameFile = step.photos.filter { photo in
            known[photo.itemID].map { $0.modifiedAt / 1_000 == photo.file.time } ?? false
        }
        let unchanged = sameFile.filter { !wasForOther($0.itemID, step) }
        undoneForOthers += sameFile.count - unchanged.count
        changeCount += 1
        var kept: Set<Int64> = []
        let restored = unchanged.filter { photo in
            guard let index = events[photo.itemID]?.firstIndex(where: {
                if case .change(photo.change, step.number) = $0.kind { true } else { false }
            }) else {
                problem = "item \(photo.itemID) doesn't know step \(step.number)"
                return false
            }
            if expect(photo, { events[photo.itemID]?[index].isUndone = !isRedo }) { return true }
            // Something that isn't from this step decides what the item has.
            events[photo.itemID]?[index].isUndone = isRedo
            let now = marks(ofItem: photo.itemID)
            let isAsWanted = switch photo.change {
            case .label(let old, let new): now.label == (isRedo ? new : old)
            case .keyword(let id, let isAdded): now.keywords.contains(id) == (isAdded == isRedo)
            }
            if !isAsWanted { kept.insert(photo.itemID) }
            return false
        }
        var inverse = Step(number: step.number, photos: restored, time: step.time)
        inverse.created = step.deleted.map(restore)
        if !step.deleted.isEmpty { restoredLinks += restored.count }
        for created in step.created.reversed() {
            if knownKeywords.values.contains(where: { $0.contains(created.id) })
                || keywords.values.contains(where: { $0.parentID == created.id }) {
                keptKeywords += 1
            } else if let keyword = keywords.removeValue(forKey: created.id) {
                inverse.deleted.insert(keyword, at: 0)
                undoneKeywords += 1
            }
        }
        if !inverse.isEmpty {
            if isRedo { undoSteps.append(inverse) } else { redoSteps.append(inverse) }
        }
        let leftOut = itemIDs(step.photos).count - itemIDs(unchanged).count + kept.count
        let restoredIDs = itemIDs(restored)
        let newNames = zip(step.deleted, inverse.created).filter { $0.name != $1.name }.map(\.1.name)
        if result.undone.leftOutCount != leftOut || result.undone.change.itemIDs != restoredIDs
            || result.undone.newNames.map(\.after) != newNames {
            problem = "undoing says that it did something else: \(result), \(leftOut) left out, \(restored), \(newNames)"
        }
        leftOutPhotos += leftOut
        keptFromMatches += kept.count
        numberedKeywords += newNames.count
        if isRedo { redonePhotos += restoredIDs.count } else { undonePhotos += restoredIDs.count }
        undoneElsewhere += restoredIDs.count { id in
            known[id].map { $0.isMissing || files[place($0)]?.time != version(of: $0)?.time } ?? false
        }
        look()
    }

    /// Whether a step was for another photo than the item has now.
    private func wasForOther(_ id: Int64, _ step: Step?) -> Bool {
        step.map { step in forOtherPhotos[id]?.contains { $0.contains(step.time) } ?? false } ?? false
    }

    /// The items of these photos, each once.
    private func itemIDs(_ photos: [ChangedPhoto]) -> [Int64] {
        photos.reduce(into: []) { ids, photo in
            if ids.last != photo.itemID { ids.append(photo.itemID) }
        }
    }

    /// A deleted keyword is there again, with a number if another one has its name now.
    private func restore(_ deleted: Keyword) -> Keyword {
        let taken = Set(keywords.values.filter { $0.parentID == deleted.parentID }.map(\.name.text))
        var name = deleted.name.text
        var number = 2
        while taken.contains(name) {
            name = "\(deleted.name.text) \(number)"
            number += 1
        }
        let keyword = Keyword(id: deleted.id, parentID: deleted.parentID, name: (try? KeywordName(name)) ?? deleted.name)
        keywords[keyword.id] = keyword
        return keyword
    }

    /// Marks a photo that was found again but not yet matched with its missing item, if
    /// the window shows it already. Otherwise two items with labels or keywords would
    /// rarely be matched. Like `changeKeyword`, it leaves the window as it is: a fresh
    /// one would hide what the catalog does with labels for outdated photos.
    private func markFoundPhoto() {
        lock.withLock {
            look()
            let missing = Set(known.values.filter { $0.isMissing && $0.isAnnotated }.compactMap { version(of: $0)?.content })
            let found = known.values.filter { item in
                !item.isMissing && item.isProvisional && window[item.id] != nil
                    && version(of: item).map { missing.contains($0.content) } ?? false
            }
            guard problem == nil, let id = found.map(\.id).sorted().randomElement(using: &keywordRandom) else { return }
            if Bool.random(using: &keywordRandom) { label(id) } else { changeKeyword(id) }
        }
    }

    /// Moves a photo with a label or keywords, and marks the new item before chidori
    /// recognizes the photo. Then it undoes all of that. Steps in random order rarely do
    /// this, but only so do two labels stop a match, or does a keyword stay that got the
    /// name of a deleted one.
    private func markMovedPhoto() async throws {
        let present = known.values.filter {
            $0.isAnnotated && $0.contentFingerprint != nil && isSame(files[place($0)], version(of: $0))
        }
        guard let old = present.sorted(by: { $0.id < $1.id }).randomElement(using: &moveRandom),
              let file = files[place(old)] else { return }
        let target = folders.randomElement(using: &moveRandom)! + "/found\(nextTime).jpg"
        steps.append("move \(place(old)) to \(target)")
        delete(place(old))
        put(file, target)
        try await rescanFolder(.folderOpen, folder(of: target))
        look()
        guard let new = known.values.first(where: { place($0) == target }), new.id != old.id else { return }
        window[new.id] = new
        let countBefore = undoSteps.count
        if Bool.random(using: &moveRandom) { label(new.id) }
        if Bool.random(using: &moveRandom), let path = deleteKeyword() { changeKeyword(new.id, adding: path) }
        try await rescan(limit: 50_000, interrupted: false)
        for _ in countBefore..<max(countBefore, undoSteps.count) { takeBack(isRedo: false) }
        for _ in 0..<Int.random(in: 0...3, using: &moveRandom) { takeBack(isRedo: true) }
    }

    /// The keywords on a path, from the top, as far as they exist.
    private func existing(_ path: [String]) -> [Keyword] {
        var found: [Keyword] = []
        for name in path {
            guard let next = keywords.values.first(where: {
                $0.parentID == found.last?.id && $0.name.text == name
            }) else { break }
            found.append(next)
        }
        return found
    }

    /// Adds one of three keywords to up to three photos that the window shows, or
    /// removes it. If one of them isn't the same photo anymore, nothing may change.
    /// - Parameters:
    ///   - chosen: One of the photos, or nil for any.
    ///   - newPath: The keyword to add, or nil to add or remove any.
    private func changeKeyword(_ chosen: Int64? = nil, adding newPath: [String]? = nil) {
        lock.withLock {
            look()
            guard problem == nil, !window.isEmpty else { return }
            let count = Int.random(in: 1...3, using: &keywordRandom)
            let others = window.keys.sorted().filter { $0 != chosen }.shuffled(using: &keywordRandom)
            let shown = ((chosen.map { [$0] } ?? []) + others).prefix(count).compactMap { window[$0] }
                // Nobody knows which one a missing twin is that was never read.
                .filter { photoSeen($0) != nil }
            guard !shown.isEmpty else { return }
            let path = newPath ?? [["Rome"], ["Italy"], ["Italy", "Rome"]].randomElement(using: &keywordRandom)!
            let isAdded = newPath != nil || Int.random(in: 0..<3, using: &keywordRandom) > 0
            steps.append("\(isAdded ? "add" : "remove") \(path) for items \(shown.map(\.id))")
            do {
                let found = existing(path)
                let change: KeywordChange
                if isAdded {
                    let names = try path.map { try KeywordName($0) }
                    let choice = KeywordChoice.new(KeywordPath(names[0], Array(names.dropFirst())), inside: nil)
                    change = try library.keywords.add([choice], to: shown)
                } else {
                    guard found.count == path.count, let keyword = found.last else { return }
                    change = try library.keywords.remove(keyword.id, from: shown)
                }
                if isAdded, let photo = change.photos.last { markedID = photo.itemID }
                // Each new one is inside the one before, with an ID that no other ever had.
                let onPath = found + change.newKeywords
                guard let id = onPath.last?.id, onPath.map(\.name.text) == path,
                      onPath.dropFirst().map(\.parentID) == onPath.dropLast().map(\.id),
                      change.newKeywords.allSatisfy({ $0.id > newestKeywordID }) else {
                    problem = "the new keywords are wrong: \(change)"
                    return
                }
                for keyword in change.newKeywords {
                    keywords[keyword.id] = keyword
                    newestKeywordID = keyword.id
                }
                // What can't be decoded gets none, but can lose what it has.
                let reached = shown.filter { !isAdded || canGetKeywords($0) }
                filesLeftOut += change.leftOutCount
                if change.leftOutCount != shown.count - reached.count {
                    problem = "the change left out other files: \(change)"
                }
                let expected = reached.filter { knownKeywords[$0.id, default: []].contains(id) != isAdded }
                if Set(change.photos.map(\.itemID)) != Set(expected.map(\.id)) {
                    problem = "the change says that it did something else: \(change)"
                }
                let photos = expected.compactMap { item in
                    photoSeen(item).map {
                        ChangedPhoto(itemID: item.id, file: $0, change: .keyword(id, isAdded: isAdded))
                    }
                }
                if isAdded { for photo in photos { startUnread(photo.itemID, photo.file) } }
                remember(photos, created: change.newKeywords)
                history.record(isAdded ? .addKeywords(count: 1) : .removeKeyword, .keywords(change))
            } catch CatalogError.mediaItemMoved, CatalogError.mediaItemNotFound {
                steps.append("  refused")
                keywordRefusals += 1
                if shown.allSatisfy({ item in
                    known[item.id].map { place($0) == place(item) && $0.modifiedAt == item.modifiedAt } ?? false
                }) {
                    problem = "a keyword for unchanged photos was refused"
                }
                look()
                return
            } catch CatalogError.noItemCanGetKeywords {
                steps.append("  refused, because none can be decoded")
                filesLeftOut += shown.count
                if !isAdded || shown.contains(where: canGetKeywords) {
                    problem = "a keyword for a photo that can be decoded was refused"
                }
                look()
                return
            } catch {
                problem = "changing keywords failed: \(error)"
                return
            }
            look()
        }
    }

    /// As the catalog has it now. The window can still take it for a photo.
    private func canGetKeywords(_ shown: MediaItem) -> Bool { known[shown.id]?.canGetKeywords == true }

    /// Deletes a keyword with those inside it, which takes them away from all photos,
    /// whatever the window shows. Returns its name after the one that it was in.
    @discardableResult
    private func deleteKeyword() -> [String]? {
        lock.withLock {
            look()
            guard problem == nil, let id = keywords.keys.sorted().randomElement(using: &deletionRandom),
                  let keyword = keywords[id] else {
                return nil
            }
            let parent = keyword.parentID.flatMap { keywords[$0] }
            // There are only two levels.
            let branch = [keyword] + keywords.values.filter { $0.parentID == id }.sorted { $0.id < $1.id }
            steps.append("delete the keywords \(branch.map(\.name.text))")
            do {
                let photos = known.values.sorted { $0.id < $1.id }.flatMap { item in
                    branch.filter { knownKeywords[item.id, default: []].contains($0.id) }.compactMap { keyword in
                        (photoSeen(item) ?? unreadFile(of: item)).map {
                            ChangedPhoto(itemID: item.id, file: $0, change: .keyword(keyword.id, isAdded: false))
                        }
                    }
                }
                let size = try library.keywords.deletionSize(of: id)
                let change = try library.keywords.delete(id)
                if change.photos.map(\.itemID) != itemIDs(photos) || change.deletedKeywords != branch
                    || size != KeywordDeletionSize(keywordCount: branch.count, photoCount: itemIDs(photos).count) {
                    problem = "deleting says that it did something else: \(size), \(change)"
                }
                for keyword in branch { keywords[keyword.id] = nil }
                remember(photos, deleted: branch)
                deletedLinks += photos.count
                history.record(.deleteKeyword, .keywords(change))
            } catch {
                problem = "deleting a keyword failed: \(error)"
                return nil
            }
            look()
            return [parent, keyword].compactMap { $0?.name.text }
        }
    }

    /// The photo that the user saw when they marked a twin that was never read.
    private func unreadFile(of item: MediaItem) -> File? {
        versions[item.modifiedAt / 1_000]?.first { $0.content == unread[item.id]?.seen }
    }

    /// The file that an item describes. Its time says which one the test wrote, or for twins
    /// its time and its fingerprint. Nil for a twin that wasn't read yet.
    private func version(of item: MediaItem) -> File? {
        let files = versions[item.modifiedAt / 1_000] ?? []
        return files.count < 2 ? files.first : files.first { file in
            item.contentFingerprint?.sha256.first == digit(file)
        }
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

    /// What the app does after a label or a new keyword. The photo can be replaced meanwhile.
    private func readFingerprintOfMarkedItem() async throws {
        guard let id = markedID else { return }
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
        let isNew = check == nil
        if isNew || limit != 50_000 {
            check = ScheduledRescan(hashingLimit: limit)
        }
        look()
        // A folder that waits for an index job isn't checked.
        let isWhole = try isNew && limit == 50_000 && library.catalog.database.activeIndexJob() == nil
        let marked = !isWhole ? [] : known.values.filter { item in
            item.isAnnotated && item.contentFingerprint != nil && hasTwin(item, among: known.values)
        }
        let changes = replacements + twinChanges
        let changesBefore = changeCount
        let isDone = await watch(interrupted: interrupted) { [self] in
            var check = lock.withLock { self.check } ?? ScheduledRescan()
            defer { lock.withLock { self.check = check } }
            try await library.indexer.rescanScheduledFolders(&check)
            check = ScheduledRescan()
        }
        if isDone { check = nil }
        if isDone, changes == replacements + twinChanges { expectInPlace(Set(marked.map(\.id)), changesBefore: changesBefore) }
    }

    private func index(interrupted: Bool) async throws {
        steps.append("index everything")
        await watch(interrupted: interrupted) { [library] in
            // An interrupted job is resumed instead.
            _ = try? queueEverything(library.catalog)
            _ = try await library.indexer.runNextJob()
        }
    }

    /// Runs `action`, and lets the user label photos and change keywords in between.
    /// Returns whether the action ended by itself, and every file could be looked up.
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
                if Int.random(in: 0..<10, using: &keywordRandom) < labelChance { changeKeyword() }
                if Int.random(in: 0..<30, using: &undoRandom) < labelChance { undoAndRedo() }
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
        var isDone = unknownPath == nil
        do {
            try await action()
        } catch {
            isDone = false
            if !interrupted { steps.append("  ended with \(error)") }
        }
        library.catalog.writer.setBeforeMatch(nil)
        library.catalog.writer.setMediaFailure(nil)
        library.nas.setBeforeMetadata(nil)
        library.nas.setBeforeHash(nil)
        library.nas.setAfterReading(nil)
        if let unknownPath { library.nas.failLookup(of: spelled(unknownPath), nil) }
        return isDone
    }

    // MARK: - Comparing

    /// Compares the catalog with what the user wants, unless both are as they were at the
    /// last look: that finds nothing new, and is so in two of three calls. SQLite counts
    /// every row that is written, in all tables and also in writes that are taken back.
    private func look() {
        lock.withLock {
            guard problem == nil else { return }
            do {
                let writes = try library.catalog.database.dbQueue.unsafeRead { $0.totalChangesCount }
                guard expectsChange || writes != writesSeen else { return }
                let before = known
                let keywordsBefore = knownKeywords
                // The photo in Other is only there for connection checks.
                known = Dictionary(uniqueKeysWithValues: try readItems()
                    .filter { !place($0).hasPrefix("library/other/") }.map { ($0.id, $0) })
                try readKeywords()
                for id in unread.keys.sorted() { endUnread(id, from: before) }
                followMatches(from: before)
                var found: [Wish: Int] = [:]
                for item in known.values {
                    if item.contentFingerprint == nil, !item.isAnnotated, isTwin(item) {
                        continue
                    }
                    guard let file = version(of: item) ?? unreadFile(of: item), item.fileSize == size(file) else {
                        problem = "unknown file: \(item)"
                        return
                    }
                    if let hash = item.contentFingerprint,
                       hash != (try fingerprint(digit(file), size: size(file))) {
                        problem = "another photo's fingerprint: \(item)"
                    }
                    let keywords = knownKeywords[item.id] ?? []
                    if marks(ofItem: item.id) != Marks(label: item.colorLabel, keywords: keywords) {
                        problem = "item \(item.id) has \(item.colorLabel?.rawValue ?? "none") \(keywords), "
                            + "but was given \(marks(ofItem: item.id))"
                        return
                    }
                    for wish in wishes(ofItem: item.id) {
                        found[wish, default: 0] += 1
                    }
                    if item.hasKeywords != !keywords.isEmpty {
                        problem = "item \(item.id) is wrong about whether it has keywords"
                    }
                    guard let old = before[item.id] else { continue }
                    // The user's own changes are already in `known`, so an item only
                    // ever gets more.
                    let hadKeywords = keywordsBefore[item.id] ?? []
                    let hasLostLabel = old.colorLabel != nil && old.colorLabel != item.colorLabel
                    if !splitIDs.contains(item.id), hasLostLabel || !hadKeywords.isSubset(of: keywords) {
                        problem = "item \(item.id) lost a label or keyword"
                    }
                    if !hadKeywords.isEmpty, hadKeywords != keywords { combinations += 1 }
                    if place(old) != place(item) {
                        if item.colorLabel != nil { moves += 1 }
                        if !keywords.isEmpty { keywordMoves += 1 }
                    }
                    if !old.isMissing, item.isMissing, files[place(item)] != nil {
                        if item.colorLabel != nil { departures += 1 }
                        if !keywords.isEmpty { keywordDepartures += 1 }
                    }
                }
                for (wish, count) in found where count > wishes[wish] ?? 0 {
                    problem = "photo \(wish.content) got \(wish.mark), which nobody gave it"
                }
                for wish in wishes.keys where found[wish] == nil {
                    problem = "photo \(wish.content) lost \(wish.mark)"
                }
                wishes = found
                writesSeen = writes
                expectsChange = false
            } catch {
                problem = "\(error)"
            }
        }
    }

    /// The file of an item was read since the last look. Then the item has only marks for its own
    /// photo, and those for the other one are on an item in its place. `look` compares all of
    /// them with what the user wants, so this only follows them.
    private func endUnread(_ id: Int64, from before: [Int64: MediaItem]) {
        guard let state = unread[id], let old = before[id], known[id]?.unreadChange == nil else { return }
        if let item = known[id] {
            if !item.isAnnotated, item.modifiedAt / 1_000 != old.modifiedAt / 1_000 {
                // It had nothing anymore, and stands for another file.
                unread[id] = nil
                return
            }
            if item.isAnnotated, version(of: item) == nil {
                // It went missing and was never read. If a twin comes back there, nobody can tell.
                unread[id]?.isUnclear = true
                return
            }
        }
        let all = marks(ofItem: id)
        let now = known[id].map { Marks(label: $0.colorLabel, keywords: knownKeywords[id] ?? []) } ?? Marks()
        let (first, seen) = owners(ofItem: id, since: state.firstStep)
        let isUnclear = state.isUnclear || !hasTwin(old, among: before.values)
        steps.append("  item \(id) was read or is gone: known \(state.known ?? 0), seen \(state.seen)"
            + (isUnclear ? ", unclear" : ""))
        // Before anything else changes, because wishes follow from it.
        let wanted = wishes(ofItem: id)
        unread[id] = nil

        let new = known.values.first { before[$0.id] == nil && place($0) == place(old) && $0.isAnnotated }
        if let new {
            splitIDs.insert(id)
            if !isUnclear { splitItems += 1 }
            events[new.id] = [Event(kind: .match(seen))]
            events[id] = known[id] == nil ? nil : (events[id] ?? []).filter { event in
                // What was given since is for the other photo. What was taken away is gone.
                switch event.kind {
                case .change(.label(_, to: _?), let step), .change(.keyword(_, isAdded: true), let step):
                    step < state.firstStep
                default: true
                }
            }
            if known[id] != nil {
                let has = marks(ofItem: id)
                events[id, default: []] += [
                    Event(kind: .lost(Marks(
                        label: first.label == nil ? has.label : nil, keywords: has.keywords.subtracting(first.keywords)
                    ))),
                    Event(kind: .match(Marks(
                        label: first.label == has.label ? nil : first.label,
                        keywords: first.keywords.subtracting(has.keywords)
                    ))),
                ]
            }
            forOtherPhotos[id, default: []].append(state.firstChange...changeCount)
        } else if let item = known[id], let content = version(of: item)?.content {
            if let first = state.known, content != first {
                if !isUnclear { takenPhotos += 1 }
                forOtherPhotos[id, default: []].append(0...(state.firstChange - 1))
            } else if seen == Marks(), state.known != nil, state.known != state.seen, item.isMissing {
                // The user took everything back before the read, which then found the other photo.
                forOtherPhotos[id, default: []].append(state.firstChange...changeCount)
            }
        }
        guard isUnclear else { return }
        unclearIDs.insert(id)
        for wish in wanted { change(wish, by: -1) }
        if known[id] == nil, new == nil {
            // Matched with a missing item of the photo that the catalog had there.
            for wish in version(of: old).map({ wishes($0.content, all) }) ?? wanted { change(wish, by: 1) }
        }
        for itemID in [id, new?.id].compactMap(\.self) where known[itemID] != nil {
            for wish in wishes(ofItem: itemID) { change(wish, by: 1) }
        }
    }

    /// Gives the marks of items that are gone to the items that took their places. Only a
    /// match may remove an item with marks, and only for the same photo.
    private func followMatches(from before: [Int64: MediaItem]) {
        for (id, old) in before where known[id] == nil {
            let marks = marks(ofItem: id)
            events[id] = nil
            guard marks != Marks() else { continue }
            let atPlace = known.values.filter { place($0) == place(old) }
            guard let item = atPlace.first(where: { isSame(version(of: $0), version(of: old)) })
                ?? atPlace.first(where: { unclearIDs.contains(id) && !$0.isMissing }) else {
                problem = "item \(id) is gone with \(marks)"
                return
            }
            events[item.id, default: []].append(Event(kind: .match(marks)))
        }
    }

    /// Reads all items at once. Reading them folder by folder took most of the test's time.
    private func readItems() throws -> [MediaItem] {
        try library.catalog.database.read { db in
            var folders = Dictionary(uniqueKeysWithValues: try CatalogDatabase.fetchFolders(db).map { ($0.id, $0) })
            return try Row.fetchAll(db, sql: "SELECT \(CatalogDatabase.mediaItemColumns) FROM media_items")
                .map { try CatalogDatabase.decodeMediaItem($0, db, folders: &folders) }
        }
    }

    /// Reads all links from the table itself, also those of items that are gone.
    private func readKeywords() throws {
        let links = try library.catalog.database.read { db in
            try Row.fetchAll(db, sql: "SELECT item_id, keyword_id FROM media_item_keywords")
                .map { ($0[0] as Int64, $0[1] as Int64) }
        }
        knownKeywords = links.reduce(into: [:]) { $0[$1.0, default: []].insert($1.1) }
        if knownKeywords.keys.contains(where: { known[$0] == nil }) {
            problem = "an item that doesn't exist has keywords"
        }
        // Each has its ID, name and place, and a refused change mustn't leave a new one.
        if try Set(library.keywords.all().keywords) != Set(keywords.values) {
            problem = "there are other keywords than the user created"
        }
    }
}

/// `CHIDORI_RANDOM_SEEDS=3000 just test --filter randomChanges` tries more, and
/// `CHIDORI_RANDOM_FIRST_SEED=151` others.
private let seedCount = ProcessInfo.processInfo.environment["CHIDORI_RANDOM_SEEDS"].flatMap(UInt64.init) ?? 150
private let firstSeed = ProcessInfo.processInfo.environment["CHIDORI_RANDOM_FIRST_SEED"].flatMap(UInt64.init) ?? 1

// Every seed is one fixed series of steps, so a failure can be repeated.
@Test func randomChangesNeverMisplaceOrLoseALabelOrKeyword() async throws {
    let results = try await withThrowingTaskGroup(of: RandomLibrary.self) { group in
        for seed in firstSeed..<firstSeed + seedCount {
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
    func total(_ count: KeyPath<RandomLibrary, Int>) -> Int { results.reduce(0) { $0 + $1[keyPath: count] } }
    print("Followed \(total(\.moves)) moves, kept \(total(\.departures)) labels with replaced photos,",
          "refused \(total(\.refusals)) labels,",
          "replaced \(total(\.replacements)) photos of the same size,",
          "read \(total(\.earlyFingerprints)) photos right after the user marked them.",
          "Keywords: \(total(\.keywordMoves)) moves, \(total(\.keywordDepartures)) kept with replaced photos,",
          "\(total(\.keywordRefusals)) refused, \(total(\.filesLeftOut)) files left out, \(total(\.combinations)) combined,",
          "\(total(\.refusedMatches)) matches refused.",
          "Undone for \(total(\.undonePhotos)) photos and redone for \(total(\.redonePhotos)),",
          "\(total(\.undoneElsewhere)) times for one that was missing or moved, left out \(total(\.leftOutPhotos)),",
          "\(total(\.keptFromMatches)) of them for what a match brought.",
          "Of the new keywords, \(total(\.undoneKeywords)) were deleted again and \(total(\.keptKeywords)) kept.",
          "Deleting keywords took \(total(\.deletedLinks)) from photos, and \(total(\.restoredLinks)) came back,",
          "\(total(\.numberedKeywords)) keywords with a number.",
          "Twins changed places \(total(\.twinChanges)) times, \(total(\.markedTwinChanges)) times with a label or",
          "keywords, and \(total(\.twinsInPlace)) were in the right place after a check.",
          "Marked where another photo was: \(total(\.takenPhotos)) items took that, \(total(\.splitItems)) were split,",
          "and undo left out \(total(\.undoneForOthers)) photos because of that")
    // Otherwise nothing was tested.
    #expect(total(\.moves) > 40)
    #expect(total(\.departures) > 40)
    // Without keywords it was 125. If their steps refreshed the window, far fewer
    // labels would come from an outdated one.
    #expect(total(\.refusals) > 100)
    #expect(total(\.replacements) > 20)
    #expect(total(\.keywordMoves) > 40)
    #expect(total(\.keywordDepartures) > 40)
    #expect(total(\.keywordRefusals) > 20)
    #expect(total(\.filesLeftOut) > 20)
    #expect(total(\.combinations) > 10)
    #expect(total(\.refusedMatches) > 10)
    #expect(total(\.earlyFingerprints) > 10)
    #expect(total(\.undonePhotos) > 100)
    #expect(total(\.redonePhotos) > 50)
    #expect(total(\.undoneElsewhere) > 20)
    #expect(total(\.leftOutPhotos) > 20)
    #expect(total(\.keptFromMatches) > 3)
    #expect(total(\.undoneKeywords) > 10)
    #expect(total(\.keptKeywords) > 3)
    #expect(total(\.deletedLinks) > 100)
    #expect(total(\.restoredLinks) > 50)
    #expect(total(\.numberedKeywords) > 10)
    #expect(total(\.markedTwinChanges) > 200)
    #expect(total(\.twinsInPlace) > 200)
    #expect(total(\.takenPhotos) > 20)
    #expect(total(\.splitItems) > 20)
    #expect(total(\.undoneForOthers) > 5)
}
