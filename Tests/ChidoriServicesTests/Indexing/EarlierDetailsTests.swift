// Covers photos that change after chidori has read their details from the catalog, in
// features/labeling/labels-and-moves.feature (decision 0017, sections 4 and 8).
import Synchronization
import Testing
import ChidoriDomain
@testable import ChidoriServices
@testable import ChidoriPersistence

/// The check has read from the catalog what it compares, and then finds another file in the new place.
/// It refuses the match, and must not save again what it had read before (#1116).
@Test func aFileThatReplacedAPhotoWhileItWasComparedKeepsWhatIGiveIt() async throws {
    let library = try MoveLibrary()
    let nas = library.nas
    nas.addFolders("Library/Old", "Library/New")
    nas.addTwin("Library/Old/1.jpg", "a")
    nas.addTwin("Library/Old/2.jpg", "b")
    try await library.indexEverything()
    try await library.rescanAll()
    try await library.labelAndRead("Library/Old/1.jpg", "Library/Old/2.jpg")
    let place = "Library/New/2.jpg"
    nas.move("Library/Old/1.jpg", to: "Library/New/1.jpg")
    nas.move("Library/Old/2.jpg", to: place)
    let reads = ReadLog()
    nas.setBeforeHash { path in
        reads.add(path)
        // The first read is for the new item, and the second one for the match.
        guard path == place, reads.paths.count(where: { $0 == place }) > 1 else { return }
        nas.addTwin(place, "c", modified: 9_000)
        throw ContentHashingError.fileChanged
    }
    try await library.rescanAll()
    nas.setBeforeHash(nil)

    #expect(nas.content(place) == "c")
    let found = try library.present(place)
    #expect(found.modifiedAt == 9_000)
    #expect(found.contentFingerprint == nil)
    #expect(found.isProvisional)

    let user = TwinUser(library)
    try await user.label(place, .blue)
    await user.read()
    for _ in 1...2 { try await library.rescanAll() }
    #expect(try library.marks(ofPhoto: "c") == ["blue"])
    #expect(try library.marks(ofPhoto: "a") == ["red"])
    #expect(try library.marksOfMissingPhotos() == ["red"])
}

/// The keyword is for the photo in the file, so the item takes that one and counts as new, and the next
/// check finds the missing item of the same photo. The job had read before that the item isn't new.
@Test func aPhotoThatIGiveAKeywordWhileItsFolderIsIndexedIsStillCompared() async throws {
    let twins = try await TwinLibrary("abc", labels: ["c": .red], isOneFolder: true)
    let library = twins.library
    let nas = library.nas
    nas.remove(twins.path("b"))
    nas.move(twins.path("c"), to: twins.path("b"))

    // The job has compared the folder with the catalog by then, and saves its photos after this read.
    let gate = TestGate()
    let hasBegun = Mutex(false)
    nas.setBeforeMetadata { path in
        guard path == twins.path("a") else { return }
        hasBegun.withLock { $0 = true }
        gate.wait()
    }
    defer { gate.open() }
    let job = Task { try await library.indexEverything() }
    try await waitUntil { hasBegun.withLock { $0 } }
    let user = TwinUser(library)
    try await user.give("Rome", twins.path("b"))
    await user.read()
    #expect(try library.present(twins.path("b")).contentFingerprint == fingerprint("c", size: 200))
    #expect(try library.present(twins.path("b")).isProvisional)
    gate.open()
    try await job.value
    nas.setBeforeMetadata(nil)

    #expect(try library.present(twins.path("b")).isProvisional)
    try await library.rescanAll()
    #expect(try library.marks(ofPhoto: "c") == ["red", "Rome"])
    #expect(try library.missingPaths().isEmpty)
}
