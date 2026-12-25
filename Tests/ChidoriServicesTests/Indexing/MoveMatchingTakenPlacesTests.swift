// Covers photos that take each other's places in features/labeling/labels-and-moves.feature.
import Synchronization
import Testing
import ChidoriDomain
@testable import ChidoriServices
@testable import ChidoriPersistence

private let place = "Library/A/place.jpg"
private let original = "Library/B/original.jpg"
private let newPlace = "Library/New/photo.jpg"

/// A library in which `place` has the content "b" and no label, `original` has the
/// content "c" and a red one, and a photo with a blue one has gone missing. That has
/// the same content as the red one if `hasTwin` is true.
private func makeLibrary(originalSize: Int64, hasTwin: Bool = false) async throws -> MoveLibrary {
    let library = try MoveLibrary()
    library.nas.addFolders("Library/A", "Library/B", "Library/New", "Library/Twin")
    library.nas.addFile(place, size: 100, modified: 1_000, content: "b")
    library.nas.addFile(original, size: originalSize, modified: 2_000, content: "c")
    library.nas.addFile("Library/Twin/twin.jpg", size: originalSize, modified: 2_000, content: hasTwin ? "c" : "d")
    try await library.indexEverything()
    try await library.rescanAll()
    try library.label(original, .red)
    try library.label("Library/Twin/twin.jpg", .blue)
    library.nas.remove("Library/Twin/twin.jpg")
    _ = try await library.rescan("Library/Twin")
    return library
}

/// Checks only the folder `New`, as after an index job. This matches just once, and the
/// next check of the library can be a day away.
private func checkNewPhotos(_ library: MoveLibrary, with indexer: CatalogIndexer? = nil) async throws {
    var check = ScheduledRescan(newPhotosIn: [try library.folder("Library/New").id], since: 0)
    try await (indexer ?? library.indexer).rescanScheduledFolders(&check)
}

/// The size of the labeled photo comes before or after that of the photo whose place it
/// takes, or is the same. With `isSizeKnown`, another new photo has it too, so matching has
/// looked for photos of that size before it finds the labeled one.
@Test(arguments: [50, 100, 200], [true, false])
func labelFollowsIntoThePlaceOfAnotherMovedPhoto(originalSize: Int64, isSizeKnown: Bool) async throws {
    let library = try await makeLibrary(originalSize: originalSize)
    let labeled = try library.item(original)
    library.nas.move(place, to: newPlace)
    library.nas.move(original, to: place)
    if isSizeKnown {
        library.nas.addFile("Library/New/other.jpg", size: originalSize, modified: 3_000, content: "e")
    }

    try await checkNewPhotos(library)

    #expect(try library.item(place).id == labeled.id)
    #expect(try library.labels(place) == [.red])
    #expect(try library.items(original).isEmpty)
    #expect(try library.labels(newPlace) == [nil])
    #expect(try library.allItems().allSatisfy { !$0.isProvisional })

    try await library.rescanAll()
    #expect(try library.labels(place) == [.red])
}

/// The photo could be either of the two missing ones, so it gets no label at all.
@Test func photoInATakenPlaceNeverGetsTheLabelOfAMissingCopy() async throws {
    let library = try await makeLibrary(originalSize: 200, hasTwin: true)
    library.nas.move(place, to: newPlace)
    library.nas.move(original, to: place)

    try await checkNewPhotos(library)
    #expect(try library.labels(place) == [nil])
    try await library.rescanAll()

    #expect(try library.labels(place) == [nil])
    #expect(try library.labels(original) == [.red])
    #expect(try library.labels("Library/Twin/twin.jpg") == [.blue])
    #expect(try library.missingPaths() == [original, "Library/Twin/twin.jpg"])
}

@Test func copyInATakenPlaceStaysWithoutTheLabel() async throws {
    let library = try await makeLibrary(originalSize: 200)
    library.nas.move(place, to: newPlace)
    library.nas.addFile(place, size: 200, modified: 2_000, content: "c")

    try await checkNewPhotos(library)
    try await library.rescanAll()

    #expect(try library.labels(place) == [nil])
    #expect(try library.labels(original) == [.red])
    #expect(try !library.item(original).isMissing)
}

/// Nobody knows yet whether the labeled photo is gone, so the one with the same content
/// stays new. It must not get the label of the missing copy meanwhile.
@Test(arguments: [true, false])
func photoInATakenPlaceWaitsIfTheOldPlaceCannotBeLookedUp(hasTwin: Bool) async throws {
    let library = try await makeLibrary(originalSize: 200, hasTwin: hasTwin)
    library.nas.move(place, to: newPlace)
    library.nas.move(original, to: place)
    library.nas.failLookup(of: original, .permissionDenied)

    try await checkNewPhotos(library)
    #expect(try library.labels(place) == [nil])
    #expect(try library.item(place).isProvisional)

    library.nas.failLookup(of: original, nil)
    try await library.rescanAll()
    #expect(try library.labels(place) == [hasTwin ? nil : .red])
    #expect(try !library.item(place).isProvisional)
}

/// How photos change places. Each letter is a place, and stands for the photo that was
/// there. `n` was empty.
private enum Rearrangement: String, CaseIterable {
    case swap = "ab ba"
    case rotation = "ab bc ca"
    case rotationBack = "ac cb ba"
    case chain = "cn bc ab"

    var moves: [(from: Character, to: Character)] {
        rawValue.split(separator: " ").map { ($0.first!, $0.last!) }
    }
}

/// Only one folder is checked first. Whatever is found there leads to the next photo, so
/// none of them may be taken for a new one before its old place was looked up.
@Test(arguments: Rearrangement.allCases, [true, false])
private func labelsFollowPhotosThatChangePlaces(_ rearrangement: Rearrangement, haveSameSize: Bool) async throws {
    let labels: [Character: Label] = ["a": .red, "b": .blue, "c": .green]
    func path(_ letter: Character) -> String { "Library/\(letter)/photo.jpg" }

    for first in "abcn" {
        let library = try MoveLibrary()
        library.nas.addFolders("Library/a", "Library/b", "Library/c", "Library/n")
        for (number, letter) in zip(Int64(1)..., "abc") {
            library.nas.addFile(
                path(letter), size: haveSameSize ? 200 : 200 + number, modified: number * 1_000, content: letter
            )
        }
        try await library.indexEverything()
        try await library.rescanAll()
        for (letter, label) in labels { try library.label(path(letter), label) }
        let old = try Dictionary(uniqueKeysWithValues: labels.keys.map { ($0, try library.item(path($0))) })

        for move in rearrangement.moves { library.nas.move(path(move.from), to: "Library/moving-\(move.from)") }
        for move in rearrangement.moves { library.nas.move("Library/moving-\(move.from)", to: path(move.to)) }
        _ = try await library.rescan("Library/\(first)")
        for item in try library.allItems() {
            guard let letter = labels.first(where: { $0.value == item.colorLabel })?.key else { continue }
            #expect(item.contentFingerprint == old[letter]?.contentFingerprint, "\(first) first")
        }
        try await library.rescanAll()

        for move in rearrangement.moves {
            let moved = try library.items(path(move.to))
            #expect(moved.map(\.id) == [old[move.from]?.id], "\(move) with \(first) first")
            #expect(moved.map(\.colorLabel) == [labels[move.from]], "\(move) with \(first) first")
        }
        #expect(try library.allItems().allSatisfy { !$0.isMissing && !$0.isProvisional }, "\(first) first")
    }
}

/// Every photo of a folder takes the name of the one before it, and the first one goes to
/// another folder. Only that one is found at first, and each leads to the next.
@Test func labelsFollowALongChainInOneCheck() async throws {
    let library = try MoveLibrary()
    let nas = library.nas
    nas.addFolders("Library/A", "Library/New")
    func path(_ number: Int) -> String { number == 0 ? newPlace : "Library/A/\(number).jpg" }
    let numbers = 1...30
    for number in numbers {
        nas.addFile(path(number), size: 200 + Int64(number), modified: Int64(number) * 1_000, content: "b")
    }
    try await library.indexEverything()
    try await library.rescanAll()
    for number in numbers { try library.label(path(number)) }
    let old = try numbers.map { try library.item(path($0)).id }
    for number in numbers { nas.move(path(number), to: path(number - 1)) }

    try await checkNewPhotos(library)

    #expect(try numbers.map { try library.items(path($0 - 1)).map(\.id) } == old.map { [$0] })
    #expect(try library.allItems().allSatisfy { !$0.isMissing && !$0.isProvisional })
}

/// Checks a chain of moves as above, but of photos that all have the size of `others` more.
/// Returns how many items matching read from the catalog.
private func itemsRead(forAChainOf length: Int, among others: Int) async throws -> Int {
    let library = try MoveLibrary()
    let nas = library.nas
    nas.addFolders("Library/A", "Library/New")
    func path(_ number: Int) -> String { number == 0 ? newPlace : "Library/A/\(number).jpg" }
    let photos = Array(zip(1...length, "123456789"))
    for (number, content) in photos {
        nas.addFile(path(number), size: 200, modified: Int64(number) * 1_000, content: content)
    }
    for number in 0..<others { nas.addFile("Library/Other/\(number).jpg", size: 200, content: "f") }
    try await library.indexEverything()
    try await library.rescanAll()
    for (number, _) in photos { try library.label(path(number)) }
    let old = try photos.map { try library.item(path($0.0)).id }
    for (number, _) in photos { nas.move(path(number), to: path(number - 1)) }

    let store = CountingStore(base: library.catalog.database)
    try await checkNewPhotos(library, with: library.indexer(reading: store))

    #expect(try photos.map { try library.item(path($0.0 - 1)).id } == old)
    return store.matchingReads.reduce(0) { sum, read in
        if case .items(let count) = read { sum + count } else { sum }
    }
}

/// Matching reads all photos of a size a few times. Each further step of a chain must read
/// only the photos it leads to.
@Test func followingAChainDoesNotReadOtherPhotosOfItsSizeAgain() async throws {
    var costs: [Int] = []
    for others in [10, 100] {
        let short = try await itemsRead(forAChainOf: 1, among: others)
        costs.append(try await itemsRead(forAChainOf: 8, among: others) - short)
    }
    #expect(costs[0] == costs[1])
}

/// Three taken places are found at once, and one of the photos there has copies that the
/// catalog lists before its old place. Two items are read at a time.
@Test func labelsFollowPhotosWithManyCopiesInSmallSteps() async throws {
    let library = try MoveLibrary()
    let nas = library.nas
    nas.addFolders("Library/A", "Library/B", "Library/New")
    let labels: [Label] = [.red, .blue, .green]
    for (number, content) in zip(1...4, "4444") { nas.addFile("Library/A/copy\(number).jpg", size: 200, content: content) }
    for (number, contents) in zip(1...3, zip("123", "456")) {
        nas.addFile("Library/A/\(number).jpg", size: 200, modified: 2_000, content: contents.0)
        nas.addFile("Library/B/\(number).jpg", size: 200, modified: 3_000, content: contents.1)
    }
    try await library.indexEverything()
    try await library.rescanAll()
    for number in 1...3 { try library.label("Library/B/\(number).jpg", labels[number - 1]) }
    #expect(try library.item("Library/A/copy4.jpg").id < library.item("Library/B/1.jpg").id)
    for number in 1...3 {
        nas.move("Library/A/\(number).jpg", to: "Library/New/\(number).jpg")
        nas.move("Library/B/\(number).jpg", to: "Library/A/\(number).jpg")
    }

    let store = CountingStore(base: library.catalog.database)
    try await checkNewPhotos(library, with: library.indexer(reading: store, batchSize: 2))

    #expect(try (1...3).map { try library.labels("Library/A/\($0).jpg") } == labels.map { [$0] })
    #expect(try (1...4).allSatisfy { try library.labels("Library/A/copy\($0).jpg") == [nil] })
    #expect(try library.allItems().allSatisfy { !$0.isMissing && !$0.isProvisional })
    #expect(store.matchingReads.allSatisfy { if case .items(let count) = $0 { count <= 2 } else { true } })
}

/// Opening a folder ends matching after any of its reads, so some places may have been
/// followed and others not. No label may be on another photo then, and the next check
/// finds the rest. The opened folder is one of the circle, or another one.
@Test(arguments: ["Library/b", "Library/Opened"])
func openingAFolderWhilePhotosAreFollowedKeepsTheirLabels(opened: String) async throws {
    let labels: [Character: Label] = ["a": .red, "b": .blue, "c": .green]
    func path(_ letter: Character) -> String { "Library/\(letter)/photo.jpg" }
    var number = 0
    var wasOpened = true
    while wasOpened {
        number += 1
        try #require(number < 100)
        let library = try MoveLibrary()
        let nas = library.nas
        nas.addFolders("Library/a", "Library/b", "Library/c", "Library/Opened")
        for (time, letter) in zip(Int64(1)..., "abc") {
            nas.addFile(path(letter), size: 200, modified: time * 1_000, content: letter)
        }
        try await library.indexEverything()
        try await library.rescanAll()
        for (letter, label) in labels { try library.label(path(letter), label) }
        let old = try labels.keys.map { (letter: $0, item: try library.item(path($0))) }
        nas.move(path("a"), to: "Library/moving")
        nas.move(path("c"), to: path("a"))
        nas.move(path("b"), to: path("c"))
        nas.move("Library/moving", to: path("b"))
        // This finds the photo "c" there.
        _ = try await library.rescan("Library/a", policy: .folderOpen)

        let openedID = try library.folder(opened).id
        let store = CountingStore(base: library.catalog.database)
        let indexer = library.indexer(reading: store, batchSize: 2)
        let opening = Mutex<Task<RescanReport, any Error>?>(nil)
        let last = number
        store.setAfterMatchingRead { _ in
            guard store.matchingReads.count == last else { return }
            // On the indexer's actor, as in `readsOfMatching`.
            indexer.assumeIsolated { indexer in
                let task = Task { try await indexer.rescanFolder(openedID, policy: .folderOpen) }
                opening.withLock { $0 = task }
            }
        }
        var rescan = ScheduledRescan()
        var wasCanceled = false
        do {
            try await indexer.matchLeftovers(&rescan)
        } catch is CancellationError {
            wasCanceled = true
        }
        let task = opening.withLock { $0 }
        _ = try await task?.value
        wasOpened = task != nil
        #expect(wasCanceled == wasOpened, "opened after read \(number)")

        let labeled = try library.allItems().filter { $0.colorLabel != nil }
        #expect(labeled.count == 3, "opened after read \(number)")
        for item in labeled {
            let first = old.first { $0.item.id == item.id }
            #expect(item.contentFingerprint == first?.item.contentFingerprint, "opened after read \(number)")
            #expect(item.colorLabel == first.flatMap { labels[$0.letter] }, "opened after read \(number)")
        }
        try await library.rescanAll()
        for (from, to) in zip("abc", "bca") as Zip2Sequence<String, String> {
            #expect(try library.labels(path(to)) == [labels[from]], "opened after read \(number)")
        }
        #expect(try library.allItems().allSatisfy { !$0.isMissing && !$0.isProvisional })
    }
    #expect(number > 8)
}
