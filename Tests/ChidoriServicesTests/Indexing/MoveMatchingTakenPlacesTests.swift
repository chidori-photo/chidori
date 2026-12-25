// Covers photos that take each other's places in features/labeling/labels-and-moves.feature.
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
private func checkNewPhotos(_ library: MoveLibrary) async throws {
    var check = ScheduledRescan(newPhotosIn: [try library.folder("Library/New").id], since: 0)
    try await library.indexer.rescanScheduledFolders(&check)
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
