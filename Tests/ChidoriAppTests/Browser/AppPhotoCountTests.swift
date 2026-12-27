// Scenarios: "The numbers are there when the library is", "The numbers follow what changes",
// "The numbers grow while indexing runs", "Many changes don't keep chidori counting", "Only the
// newest count stays" and "Counting never holds me up" in features/browsing/photo-counts.feature.
import Testing
import ChidoriDomain
@testable import ChidoriApp

private let allNumbers = ["Library": 4, "Photos": 3, "Other": 1, "Empty": 0]

@MainActor
@Test func theNumbersComeOnceTheLibraryIsThere() async throws {
    let library = try await CountedLibrary()
    defer { library.remove() }
    let gate = AppTestGate()
    defer { gate.open() }
    library.probe.holdNextCount(with: gate)

    try await library.start()
    #expect(library.model.folderRows.count == 4)
    #expect(library.numbers.isEmpty)
    await waitUntil { library.probe.startedCount == 1 }
    // Neither opening a folder nor a change waits for the count.
    await library.model.selectFolder(try library.id("Photos"))
    #expect(library.model.folderContents?.items.count == 3)
    await library.model.setFolderLabel(.red, for: [try library.id("Other")])
    #expect(library.model.folderList.known([try library.id("Other")]).first?.colorLabel == .red)
    #expect(library.numbers.isEmpty)

    gate.open()
    await library.finishCounting()
    #expect(library.numbers == allNumbers)
    #expect(!library.probe.wasOnMainThread)
}

@MainActor
@Test func nothingIsShownThatIsNotKnown() async throws {
    let library = try await CountedLibrary(isIndexed: false)
    defer { library.remove() }
    try await library.start()
    await library.finishCounting()
    #expect(library.model.photoCounts.isEmpty)

    await library.model.indexEverything()
    await library.finishCounting()
    #expect(library.numbers == allNumbers)

    // After an error, the numbers may be wrong.
    library.probe.setFails(true)
    await library.model.refreshLibrary()
    await library.finishCounting()
    #expect(library.model.photoCounts.isEmpty)
}

@MainActor
@Test func theNumbersFollowAMovedPhoto() async throws {
    let library = try await CountedLibrary()
    defer { library.remove() }
    try await library.start()
    await library.finishCounting()
    #expect(library.numbers == allNumbers)

    library.fileSystem.setListing([CountedLibrary.file("a.jpg"), CountedLibrary.file("b.jpg", size: 200)], at: CountedLibrary.root + "/Photos")
    library.fileSystem.setListing([CountedLibrary.file("o.jpg", size: 400), CountedLibrary.file("c.jpg", size: 300)], at: CountedLibrary.root + "/Other")
    await library.model.rescanIndexedFolders()
    await library.finishCounting()
    #expect(library.numbers == ["Library": 4, "Photos": 2, "Other": 2, "Empty": 0])
}

@MainActor
@Test func theNumbersFollowWhatOpeningAFolderFinds() async throws {
    let library = try await CountedLibrary()
    defer { library.remove() }
    try await library.start()
    await library.finishCounting()
    #expect(library.numbers == allNumbers)

    library.fileSystem.setListing([CountedLibrary.file("a.jpg"), CountedLibrary.file("b.jpg", size: 200)], at: CountedLibrary.root + "/Photos")
    await library.model.selectFolder(try library.id("Photos"))
    await library.finishCounting()
    #expect(library.numbers == ["Library": 3, "Photos": 2, "Other": 1, "Empty": 0])

    // Another folder is open by the time a new photo is found.
    library.fileSystem.setListing([CountedLibrary.file("o.jpg", size: 400), CountedLibrary.file("new.jpg", size: 500)], at: CountedLibrary.root + "/Other")
    library.decoder.hold()
    let other = try library.id("Other")
    let opening = Task { await library.model.selectFolder(other) }
    await waitUntil { library.model.isRescanning }
    library.model.selectedSource = .folder(try library.id("Empty"))
    library.decoder.release()
    await opening.value
    await library.finishCounting()
    #expect(library.numbers == ["Library": 4, "Photos": 2, "Other": 2, "Empty": 0])
}

@MainActor
@Test func aCountThatRunsIsFinishedAndThenAnotherOneFollows() async throws {
    let library = try await CountedLibrary()
    defer { library.remove() }
    let (count, pause) = (AppTestGate(), AppTestGate())
    defer { count.open(); pause.open() }
    library.probe.holdNextCount(with: count)
    library.pauses.holdNext(with: pause)
    try await library.start()
    await waitUntil { library.probe.readCount == 1 }

    library.fileSystem.setListing([CountedLibrary.file("a.jpg")], at: CountedLibrary.root + "/Photos")
    await library.model.selectFolder(try library.id("Photos"))
    #expect(library.numbers.isEmpty)
    count.open()
    await waitUntil { library.pauses.startedCount == 1 }
    #expect(library.numbers == allNumbers, "a series of changes doesn't keep numbers away")
    #expect(library.probe.startedCount == 1)

    pause.open()
    await library.finishCounting()
    #expect(library.numbers == ["Library": 2, "Photos": 1, "Other": 1, "Empty": 0])
    #expect(library.probe.startedCount == 2)
}

/// Without indexing, because there is no other limit then.
@MainActor
@Test func manyChangesAreCountedOnceMoreAfterThePause() async throws {
    let library = try await CountedLibrary()
    defer { library.remove() }
    let pause = AppTestGate()
    defer { pause.open() }
    library.pauses.holdNext(with: pause)
    try await library.start()
    // The first count doesn't wait for a pause.
    await waitUntil { library.pauses.startedCount == 1 }
    #expect(library.numbers == allNumbers)

    for left in [["a.jpg", "b.jpg"], ["a.jpg"], []] {
        library.fileSystem.setListing(left.map { CountedLibrary.file($0) }, at: CountedLibrary.root + "/Photos")
        await library.model.rescanIndexedFolders()
        await library.model.refreshLibrary()
    }
    // Any of these counts would have begun by now.
    for _ in 0..<300 { await Task.yield() }
    #expect(library.probe.startedCount == 1)
    #expect(library.numbers == allNumbers)

    pause.open()
    await library.finishCounting()
    #expect(library.probe.startedCount == 2)
    #expect(library.numbers == ["Library": 1, "Photos": 0, "Other": 1, "Empty": 0])
}

/// Each poll asks for new numbers, 200 times a second here.
@MainActor
@Test func indexingDoesNotCountWithEveryPoll() async throws {
    let library = try await CountedLibrary(isIndexed: false)
    defer { library.remove() }
    let pause = AppTestGate()
    defer { pause.open() }
    library.pauses.holdNext(with: pause)
    try await library.start()
    await waitUntil { library.pauses.startedCount == 1 }

    library.decoder.hold()
    let job = Task { await library.model.indexEverything() }
    await waitUntil { library.model.indexProgress != nil }
    let polls = library.model.loadGeneration
    await waitUntil { library.model.loadGeneration >= polls + 20 }
    #expect(library.probe.startedCount == 1)

    library.decoder.release()
    await job.value
    #expect(library.probe.startedCount == 1, "also when it ends")
    pause.open()
    await library.finishCounting()
    #expect(library.numbers == allNumbers)
}

@MainActor
@Test func theNumbersGrowWhileIndexingRuns() async throws {
    let library = try await CountedLibrary(isIndexed: false)
    defer { library.remove() }
    let gate = AppTestGate()
    defer { gate.open() }
    library.fileSystem.setBeforeListing { path in
        if path.hasSuffix("/Photos") { gate.blockUntilOpen() }
    }
    try await library.start()
    let job = Task { await library.model.indexEverything() }
    await waitUntil { library.numbers == ["Library": 1, "Other": 1, "Empty": 0] }
    #expect(library.model.isIndexing)
    gate.open()
    await job.value
    await library.finishCounting()
    #expect(library.numbers == allNumbers)
}
