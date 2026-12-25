// Covers labels and keywords of twins in features/labeling/labels-and-moves.feature
// (decision 0017, section 8).
import Foundation
import Testing
import ChidoriDomain
@testable import ChidoriServices
@testable import ChidoriPersistence

/// What decision 0017 gives up. Nothing else may put a label on another photo than the user saw.
enum AcceptedTwinCase: String, CaseIterable, Sendable {
    /// The photo in a place isn't the one the catalog knows there. It gets its first label, and
    /// chidori quits, can't read it, or the file leaves before it was read.
    case notReadInTime
    /// A photo with a label or keywords gets another one there.
    case hadALabel
    /// Undo gives something back to a place that stands for the other photo by now, because it
    /// compares only size and time (#592).
    case undoneAcrossTheSwap
}

/// Twins named after their contents, in places with the same names, and what happens to them.
private final class TwinStory {
    private(set) var twins: TwinLibrary
    private(set) var user: TwinUser
    private let folder: URL
    private var path: String { folder.appendingPathComponent("catalog.sqlite").path }
    /// The content in each place.
    private var contents: [Character: Character] = [:]

    init(_ letters: String) async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("chidori-twins-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let catalog = try makeCatalog(path: folder.appendingPathComponent("catalog.sqlite").path)
        twins = try await TwinLibrary(letters, labels: [:], catalog: catalog)
        user = TwinUser(twins.library)
        for letter in letters { contents[letter] = letter }
    }

    deinit { try? FileManager.default.removeItem(at: folder) }

    var library: MoveLibrary { twins.library }

    /// "ab ba" swaps two photos, and "an" moves one.
    func move(_ moves: String) {
        twins.rearrange(moves)
        let pairs = moves.split(separator: " ").map { ($0.first!, $0.last!) }
        let moved = pairs.map { contents[$0.0] }
        for pair in pairs { contents[pair.0] = nil }
        for (pair, content) in zip(pairs, moved) { contents[pair.1] = content }
    }

    /// They change places, and a check notices nothing.
    func swapUnnoticed() async throws {
        move("ab ba")
        try await check(1)
    }

    func delete(_ place: Character) {
        library.nas.remove(twins.path(place))
        contents[place] = nil
    }

    func add(_ content: Character, at place: Character) {
        library.nas.addTwin(twins.path(place), content)
        contents[place] = content
    }

    func give(_ mark: String, _ place: Character) async throws { try await user.mark(twins.path(place), mark) }
    func removeLabel(_ place: Character) async throws { try await user.label(twins.path(place), nil) }
    func undo() async throws { _ = try await user.undo() }
    func read() async { await user.read() }
    func check(_ count: Int = 3) async throws { for _ in 0..<count { try await library.rescanAll() } }
    func open(_ place: Character) async throws { _ = try await library.rescan("Library/\(place)", policy: .folderOpen) }

    /// The app reads what it has to, but can't read any photo, or only not the one in `place`.
    func failToRead(_ place: Character? = nil) async {
        library.nas.setBeforeHash { [path = place.map(twins.path)] name in
            if path == nil || name == path { throw ContentHashingError.permissionDenied }
        }
        await read()
    }

    func canReadAgain() { library.nas.setBeforeHash(nil) }

    /// Closes the catalog's file and opens it again.
    func quit() throws {
        twins = try TwinLibrary(twins, reopenedFrom: path)
        user = TwinUser(twins.library)
    }

    /// What each photo has, by its content, and what is on missing items.
    func result() throws -> String {
        var parts: [String] = []
        for content in contents.values.sorted() {
            let marks = try library.marks(ofPhoto: content).sorted()
            if !marks.isEmpty { parts.append("\(content): \(marks.joined(separator: " "))") }
        }
        let missing = try library.marksOfMissingPhotos().sorted()
        if !missing.isEmpty { parts.append("missing: \(missing.joined(separator: " "))") }
        return parts.joined(separator: ", ")
    }
}

private struct TwinCase: CustomTestStringConvertible, Sendable {
    let testDescription: String
    let letters: String
    /// As `TwinStory.result` says it, after three checks.
    let expected: String
    /// If the result isn't what the user meant.
    let accepted: AcceptedTwinCase?
    let story: @Sendable (TwinStory) async throws -> Void

    init(
        _ name: String, _ expected: String, _ accepted: AcceptedTwinCase? = nil, among letters: String = "ab",
        _ story: @escaping @Sendable (TwinStory) async throws -> Void
    ) {
        testDescription = name
        self.letters = letters
        self.expected = expected
        self.accepted = accepted
        self.story = story
    }
}

/// Each photo is named after its first place. In most stories, `a` and `b` change places, so
/// what the user gives to the photo in place a is for b.
private let twinCases: [TwinCase] = [
    // The first label after a swap that nobody noticed.
    .init("swap, red, read", "b: red") { try await $0.swapUnnoticed(); try await $0.give("red", "a"); await $0.read() },
    .init("swap, red, quit", "a: red", .notReadInTime) {
        try await $0.swapUnnoticed(); try await $0.give("red", "a"); try $0.quit()
    },
    .init("swap, red, can't be read", "a: red", .notReadInTime) {
        try await $0.swapUnnoticed(); try await $0.give("red", "a")
        await $0.failToRead(); try await $0.check(1); $0.canReadAgain()
    },
    .init("swap, red, read, swap back", "b: red") {
        try await $0.swapUnnoticed(); try await $0.give("red", "a"); await $0.read(); $0.move("ab ba")
    },
    .init("swap, red, the other place can't be read, swap back", "b: red") {
        try await $0.swapUnnoticed(); try await $0.give("red", "a")
        await $0.failToRead("b"); $0.canReadAgain(); $0.move("ab ba")
    },
    .init("swap, blue, deleted before the read", "a: blue", .notReadInTime) {
        try await $0.swapUnnoticed(); try await $0.give("blue", "a"); $0.delete("a"); await $0.read()
    },
    .init("swap, blue, moved before the read", "a: blue", .notReadInTime) {
        try await $0.swapUnnoticed(); try await $0.give("blue", "a"); $0.move("an"); await $0.read()
    },
    .init("swap, red, removed, read, undo", "b: red") {
        try await $0.swapUnnoticed(); try await $0.give("red", "a"); try await $0.removeLabel("a")
        await $0.read(); try await $0.undo(); await $0.read()
    },
    // The user sees `a`, but it is `b` that is read. On `origin/main`, too.
    .init("red, swap, read", "b: red") { try await $0.give("red", "a"); $0.move("ab ba"); await $0.read() },
    .init("b has Rome, swap, red on b", "b: Rome red") {
        try await $0.give("Rome", "b"); await $0.read(); $0.move("ab ba"); try await $0.give("red", "a"); await $0.read()
    },
    // It had a label before.
    .init("a is red, swap, green", "a: green", .hadALabel) {
        try await $0.give("red", "a"); await $0.read(); $0.move("ab ba"); try await $0.give("green", "a"); await $0.read()
    },
    .init("a is red, swap, Rome", "a: Rome red", .hadALabel) {
        try await $0.give("red", "a"); await $0.read(); $0.move("ab ba"); try await $0.give("Rome", "a"); await $0.read()
    },
    .init("a is red, b is blue, swap, green", "a: green, b: blue", .hadALabel) {
        try await $0.give("red", "a"); try await $0.give("blue", "b"); await $0.read()
        $0.move("ab ba"); try await $0.give("green", "a"); await $0.read()
    },
    .init("a is red, b is blue, swap, Rome", "a: Rome red, b: blue", .hadALabel) {
        try await $0.give("red", "a"); try await $0.give("blue", "b"); await $0.read()
        $0.move("ab ba"); try await $0.give("Rome", "a"); await $0.read()
    },
    .init("a is red, swap, green, Rome, label removed", "a: Rome", .hadALabel) {
        try await $0.give("red", "a"); await $0.read(); $0.move("ab ba")
        try await $0.give("green", "a"); try await $0.give("Rome", "a"); try await $0.removeLabel("a"); await $0.read()
    },
    .init("a is red, swap, blue, quit, green, undo", "a: blue", .hadALabel) {
        try await $0.give("red", "a"); await $0.read(); $0.move("ab ba"); try await $0.give("blue", "a")
        try $0.quit(); try await $0.give("green", "a"); try await $0.undo(); await $0.read()
    },
    .init("swap, blue, quit, green, undo", "a: blue", .notReadInTime) {
        try await $0.swapUnnoticed(); try await $0.give("blue", "a")
        try $0.quit(); try await $0.give("green", "a"); try await $0.undo(); await $0.read()
    },
    // Undo.
    .init("red, removed, swap, undo", "a: red") {
        try await $0.give("red", "a"); await $0.read(); try await $0.removeLabel("a")
        try await $0.swapUnnoticed(); try await $0.undo(); await $0.read()
    },
    .init("a is red, swap, Rome, undo", "a: red") {
        try await $0.give("red", "a"); await $0.read(); $0.move("ab ba"); try await $0.give("Rome", "a"); try await $0.undo()
    },
    .init("a is red, swap, Rome, undone twice", "") {
        try await $0.give("red", "a"); await $0.read(); $0.move("ab ba"); try await $0.give("Rome", "a")
        await $0.read(); try await $0.check(1); try await $0.undo(); try await $0.undo()
    },
    .init("red, removed, swap, green, undo", "") {
        try await $0.give("red", "a"); await $0.read(); try await $0.removeLabel("a"); $0.move("ab ba")
        try await $0.give("green", "a"); await $0.read(); try await $0.undo(); await $0.read()
    },
    .init("red, removed, swap, green, undone twice", "b: red", .undoneAcrossTheSwap) {
        try await $0.give("red", "a"); await $0.read(); try await $0.removeLabel("a"); $0.move("ab ba")
        try await $0.give("green", "a"); await $0.read(); try await $0.undo(); try await $0.undo(); await $0.read()
    },
    .init("a is red, swap, green on a, red removed from b, undo", "a: green, b: red", .undoneAcrossTheSwap) {
        try await $0.give("red", "a"); await $0.read(); $0.move("ab ba")
        try await $0.give("green", "b"); try await $0.removeLabel("a"); await $0.read()
        try await $0.undo(); await $0.read()
    },
    // No swap at all.
    .init("red, deleted", "missing: red") { try await $0.give("red", "a"); await $0.read(); $0.delete("a") },
    .init("red, moved before the read", "a: red") { try await $0.give("red", "a"); $0.move("an"); await $0.read() },
    .init("red, quit, moved", "a: red") { try await $0.give("red", "a"); try $0.quit(); $0.move("an") },
    .init("red, can't be read, moved", "a: red") {
        try await $0.give("red", "a"); await $0.failToRead("a"); $0.canReadAgain(); $0.move("an")
    },
    .init("red, read, moved", "a: red") { try await $0.give("red", "a"); await $0.read(); $0.move("an") },
    .init("without a twin: red, moved before the read", "a: red", among: "a") {
        try await $0.give("red", "a"); $0.move("an"); await $0.read()
    },
    .init("red, only its time changes before the read", "a: red") {
        try await $0.give("red", "a")
        $0.library.nas.addTwin($0.twins.path("a"), "a", modified: 9_000)
        await $0.read()
    },
    .init("red, moved away and back before the read", "a: red") {
        try await $0.give("red", "a"); $0.move("an"); try await $0.check(1); $0.move("na")
    },
    .init("red, moved, the new item gets Rome and loses it", "a: red") {
        try await $0.give("red", "a"); await $0.read(); $0.move("an")
        try await $0.open("a"); try await $0.open("n"); try await $0.give("Rome", "n"); try await $0.undo()
    },
    // Both places are labeled one after the other, and the catalog had the same photo in both.
    .init("swap, red, read, green on a, a third twin", "a: green, b: red") {
        try await $0.swapUnnoticed(); try await $0.give("red", "a"); await $0.read()
        try await $0.give("green", "b"); await $0.read()
        $0.add("c", at: "n"); try await $0.library.indexEverything()
    },
    .init("swap, red, read, removed, green on a, b moves", "a: green") {
        try await $0.swapUnnoticed(); try await $0.give("red", "a"); await $0.read(); try await $0.removeLabel("a")
        try await $0.give("green", "b"); await $0.read(); $0.move("an")
    },
]

@Test(arguments: twinCases)
private func aLabelStaysOnTheTwinThatTheUserSaw(_ twinCase: TwinCase) async throws {
    let story = try await TwinStory(twinCase.letters)
    try await twinCase.story(story)
    try await story.check()
    #expect(try story.result() == twinCase.expected)
}
