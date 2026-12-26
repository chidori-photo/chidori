// Scenarios: features/labeling/keyword-counts.feature
#if DEBUG
import AppKit
import SwiftUI
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

// MARK: - When the numbers change

@MainActor
@Test func theNumbersOfTheKeywordsFollowWhatIChange() async throws {
    let library = try await CountedLibrary()
    defer { library.remove() }
    let model = library.model
    try await library.startWithKeywordList()
    await library.finishCounting()
    #expect(!library.keywordProbe.wasOnMainThread)

    try model.select(["a.jpg", "b.jpg"])
    await model.addKeywords("Italy > Rome")
    await library.finishCounting()
    #expect(try library.keywordNumbers() == ["Italy": 2, "Italy > Rome": 2])
    // One of them has both, and another folder is part of the library too.
    try model.select(["a.jpg"])
    await model.addKeywords("Italy > Pisa")
    await model.selectFolder(try library.id("Other"))
    try model.select(["o.jpg"])
    await model.addKeywords("Italy")
    await library.finishCounting()
    #expect(try library.keywordNumbers() == ["Italy": 3, "Italy > Rome": 2, "Italy > Pisa": 1])

    await model.takeBack(.undo).value
    await library.finishCounting()
    #expect(try library.keywordNumbers()["Italy"] == 2)
    await model.takeBack(.redo).value
    await library.finishCounting()
    #expect(try library.keywordNumbers()["Italy"] == 3)

    model.askToDeleteKeyword(try model.keywordID("Italy > Rome"))
    await model.newestChange?.value
    model.deleteKeyword(try #require(model.keywordList.deletion))
    await model.newestChange?.value
    await library.finishCounting()
    #expect(try library.keywordNumbers() == ["Italy": 2, "Italy > Pisa": 1])

    // The one that is open is Other. A photo of the folder before is gone.
    library.fileSystem.setListing([CountedLibrary.file("b.jpg", size: 200)], at: CountedLibrary.root + "/Photos")
    await model.rescanIndexedFolders()
    await library.finishCounting()
    #expect(try library.keywordNumbers() == ["Italy": 1, "Italy > Pisa": 0])
}

@MainActor
@Test func countingTheKeywordsHoldsNothingUp() async throws {
    let library = try await CountedLibrary()
    defer { library.remove() }
    let model = library.model
    let gate = AppTestGate()
    defer { gate.open() }
    library.keywordProbe.holdNextCount(with: gate)
    try await library.startWithKeywordList()
    await waitUntil { library.keywordProbe.startedCount == 1 }

    await model.selectFolder(try library.id("Other"))
    try model.select(["o.jpg"])
    await model.addKeywords("Italy")
    #expect(try model.savedKeywords(of: ["o.jpg"]) == [["Italy"]])
    #expect(model.keywordList.rows.map(\.path) == ["Italy"])
    #expect(model.keywordList.photoCounts.isEmpty, "nobody knows them yet")
    gate.open()
    await library.finishCounting()
    // The first count didn't know the keyword, so another one followed.
    #expect(try library.keywordNumbers() == ["Italy": 1])
    #expect(library.keywordProbe.startedCount == 2)

    library.keywordProbe.setFails(true)
    await model.addKeywords("Rome")
    await library.finishCounting()
    #expect(model.keywordList.photoCounts.isEmpty, "they may be wrong")
}

@MainActor
@Test func labelingQuicklyCountsOnceMoreAfterThePause() async throws {
    let library = try await CountedLibrary()
    defer { library.remove() }
    let model = library.model
    try await library.startWithKeywordList()
    await library.finishCounting()
    let (counts, pauses) = (library.keywordProbe.startedCount, library.pauses.startedCount)
    let pause = AppTestGate()
    defer { pause.open() }
    library.pauses.holdNext(with: pause)
    try model.select(["a.jpg"])
    await model.addKeywords("Italy")
    await waitUntil { library.pauses.startedCount == pauses + 1 }
    #expect(try library.keywordNumbers() == ["Italy": 1], "the first change is counted at once")

    for name in ["b.jpg", "c.jpg"] {
        try model.select([name])
        await model.addKeywords("Italy")
    }
    // Any of these counts would have begun by now.
    for _ in 0..<300 { await Task.yield() }
    #expect(library.keywordProbe.startedCount == counts + 1)
    pause.open()
    await library.finishCounting()
    #expect(library.keywordProbe.startedCount == counts + 2)
    #expect(try library.keywordNumbers() == ["Italy": 3])
}

@MainActor
@Test func onlyNumbersThatICanSeeAreCounted() async throws {
    let library = try await CountedLibrary()
    defer { library.remove() }
    let model = library.model
    try await library.startWithKeywordList()
    await library.finishCounting()
    model.showsRightPanel = false
    let count = library.keywordProbe.startedCount
    try model.select(["a.jpg"])
    await model.addKeywords("Italy")
    await model.refreshLibrary()
    await library.finishCounting()
    #expect(library.keywordProbe.startedCount == count)
    try library.showPanel()
    await library.finishCounting()
    #expect(try library.keywordNumbers() == ["Italy": 1])

    model.expandsKeywordList = false
    let closed = library.keywordProbe.startedCount
    try model.select(["b.jpg"])
    await model.addKeywords("Italy")
    await library.finishCounting()
    #expect(library.keywordProbe.startedCount == closed)
    model.expandsKeywordList = true
    await library.finishCounting()
    #expect(try library.keywordNumbers() == ["Italy": 2])
}

@MainActor
@Test func openingTheListAgainShowsNoOldNumbers() async throws {
    let library = try await CountedLibrary()
    defer { library.remove() }
    let model = library.model
    try await library.startWithKeywordList()
    try model.select(["a.jpg"])
    await model.addKeywords("Italy")
    await library.finishCounting()
    #expect(try library.keywordNumbers() == ["Italy": 1])

    // Nothing has changed, so the numbers are there at once.
    let (unchanged, changed) = (AppTestGate(), AppTestGate())
    defer { unchanged.open(); changed.open() }
    library.keywordProbe.holdNextCount(with: unchanged)
    model.showsRightPanel = false
    try library.showPanel()
    #expect(try library.keywordNumbers() == ["Italy": 1])
    unchanged.open()
    await library.finishCounting()

    model.showsRightPanel = false
    try model.select(["b.jpg", "c.jpg"])
    await model.addKeywords("Italy")
    library.keywordProbe.holdNextCount(with: changed)
    try library.showPanel()
    #expect(try library.keywordNumbers() == [:], "3 photos have it, and nobody has counted them")
    changed.open()
    await library.finishCounting()
    #expect(try library.keywordNumbers() == ["Italy": 3])
}

@MainActor
@Test func openingTheListCountsAtOnceDuringThePause() async throws {
    let library = try await CountedLibrary()
    defer { library.remove() }
    let model = library.model
    try await library.startWithKeywordList()
    await library.finishCounting()
    let pauses = library.pauses.startedCount
    let pause = AppTestGate()
    defer { pause.open() }
    library.pauses.holdNext(with: pause)
    try model.select(["a.jpg"])
    await model.addKeywords("Italy")
    await waitUntil { library.pauses.startedCount == pauses + 1 }
    let count = library.keywordProbe.startedCount

    model.showsRightPanel = false
    try model.select(["b.jpg"])
    await model.addKeywords("Italy")
    #expect(library.keywordProbe.startedCount == count)
    let gate = AppTestGate()
    defer { gate.open() }
    library.keywordProbe.holdNextCount(with: gate)
    model.showsRightPanel = true
    // The pause hasn't ended.
    await waitUntil { library.keywordProbe.startedCount == count + 1 }

    // When the time of that pause is over, the count that runs is still the only one.
    try model.select(["c.jpg"])
    await model.addKeywords("Italy")
    pause.open()
    for _ in 0..<300 { await Task.yield() }
    #expect(library.keywordProbe.startedCount == count + 1)
    gate.open()
    await library.finishCounting()
    #expect(library.keywordProbe.startedCount == count + 2)
    #expect(try library.keywordNumbers() == ["Italy": 3])
}

@MainActor
@Test func closingTheListEndsTheWaitForTheNextCount() async throws {
    let library = try await CountedLibrary()
    defer { library.remove() }
    let model = library.model
    try await library.startWithKeywordList()
    await library.finishCounting()
    let pauses = library.pauses.startedCount
    let pause = AppTestGate()
    defer { pause.open() }
    library.pauses.holdNext(with: pause)
    try model.select(["a.jpg"])
    await model.addKeywords("Italy")
    await waitUntil { library.pauses.startedCount == pauses + 1 }
    try model.select(["b.jpg"])
    await model.addKeywords("Italy")
    let count = library.keywordProbe.startedCount

    model.expandsKeywordList = false
    #expect(try library.keywordNumbers() == [:], "they are from before the second photo")
    pause.open()
    await library.finishCounting()
    for _ in 0..<300 { await Task.yield() }
    #expect(library.keywordProbe.startedCount == count)
}

@MainActor
@Test func aCountFromBeforeIClosedTheListIsFinishedButNotShown() async throws {
    let library = try await CountedLibrary()
    defer { library.remove() }
    let model = library.model
    try await library.startWithKeywordList()
    try model.select(["a.jpg"])
    await model.addKeywords("Italy")
    await library.finishCounting()
    let count = library.keywordProbe.startedCount
    let (first, second) = (AppTestGate(), AppTestGate())
    defer { first.open(); second.open() }
    library.keywordProbe.holdNextCount(with: first)
    try model.select(["b.jpg"])
    await model.addKeywords("Italy")
    await waitUntil { library.keywordProbe.startedCount == count + 1 }
    library.keywordProbe.holdNextCount(with: second)

    model.showsRightPanel = false
    #expect(try library.keywordNumbers() == [:], "they are from before the second photo")
    try model.select(["c.jpg"])
    await model.addKeywords("Italy")
    model.showsRightPanel = true
    #expect(try library.keywordNumbers() == [:])
    for _ in 0..<300 { await Task.yield() }
    #expect(library.keywordProbe.startedCount == count + 1, "never two at a time")

    // The next one follows without a pause.
    let pauses = library.pauses.startedCount
    first.open()
    await waitUntil { library.keywordProbe.startedCount == count + 2 }
    #expect(library.pauses.startedCount == pauses)
    #expect(try library.keywordNumbers() == [:], "the first one doesn't know the third photo")
    // A change that waits for a count isn't counted anymore once the list is closed.
    await model.addKeywords("Rome")
    model.showsRightPanel = false
    second.open()
    await library.finishCounting()
    #expect(library.keywordProbe.startedCount == count + 2)
    #expect(try library.keywordNumbers() == [:])
    try library.showPanel()
    await library.finishCounting()
    #expect(try library.keywordNumbers() == ["Italy": 3, "Rome": 1])
}

/// Whatever reads a value that didn't change isn't drawn again.
@MainActor
@Test func onlyANewNumberUpdatesTheList() async throws {
    let library = try await CountedLibrary()
    defer { library.remove() }
    let model = library.model
    try await library.startWithKeywordList()
    try model.select(["a.jpg"])
    await model.addKeywords("Italy")
    await library.finishCounting()
    let (list, numbers) = (OpenCounter(), OpenCounter())
    withObservationTracking {
        _ = (model.keywordList.rows, model.keywordList.marks, model.keywordList.highlighted)
    } onChange: { list.increment() }
    withObservationTracking { _ = model.keywordList.photoCounts } onChange: { numbers.increment() }

    // Something else may have changed, but every number is the same.
    let count = library.keywordProbe.startedCount
    await model.refreshLibrary()
    await library.finishCounting()
    #expect(library.keywordProbe.startedCount > count)
    #expect((list.value, numbers.value) == (0, 0))

    try library.environment.photoKeywords.add(
        [.existing(model.keywordID("Italy"))],
        to: #require(model.folderContents?.items.filter { $0.displayName == "b.jpg" }))
    await model.refreshLibrary()
    await library.finishCounting()
    #expect(try library.keywordNumbers() == ["Italy": 2])
    #expect((list.value, numbers.value) == (0, 1))
}

// MARK: - The rows

private let longPath = "Places > Portugal > Lisbon > Alfama > 2024-08-17 Summer holidays with the whole family"

/// Family, Italy > Rome, and Places with a long name deep inside it, all open.
@MainActor
private func makeModel(_ counts: [String: Int] = [:]) async throws -> AppModel {
    let (model, _) = try makeKeywordModel()
    try model.createKeywords("\(longPath), Places > Portugal > Porto")
    model.expandsKeywording = false
    model.expandsRecentKeywords = false
    model.expandsKeywordList = true
    await model.readKeywordTree()
    for path in ["Italy", "Places", "Places > Portugal", "Places > Portugal > Lisbon", "Places > Portugal > Lisbon > Alfama"] {
        model.keywordList.setOpen(true, try model.keywordID(path))
    }
    try model.show(counts)
    return model
}

@MainActor
private extension AppModel {
    /// The numbers by the paths of the keywords.
    func show(_ counts: [String: Int]) throws {
        keywordList.photoCounts = Dictionary(uniqueKeysWithValues: try counts.map { (try keywordID($0), $1) })
    }
}

private let paths = [
    "Family", "Italy", "Italy > Rome", "Places", "Places > Portugal", "Places > Portugal > Lisbon",
    "Places > Portugal > Lisbon > Alfama", longPath, "Places > Portugal > Porto",
]

private extension DrawnView {
    /// The right end of a row between its mark and its arrow, as wide as this many points.
    func endOfRow(_ path: String, width: CGFloat) throws -> NSRect {
        let arrow = try frameInPanel("Filter by \(path)")
        return NSRect(x: arrow.minX - width, y: arrow.minY, width: width, height: arrow.height)
    }

    /// Where the letters in a part of the view begin and end.
    func ends(in frame: NSRect) -> (start: Double, end: Double) {
        let start = text(in: frame).start
        // The narrowest part at the right with any text in it.
        var width = 0.5
        while width < frame.width,
              text(in: NSRect(x: frame.maxX - width, y: frame.minY, width: width, height: frame.height)).pixels == 0 {
            width += 0.5
        }
        return (start, frame.maxX - width)
    }
}

extension WindowTests {
    private func draw(_ model: AppModel, _ appearance: NSAppearance.Name = .aqua) async throws -> DrawnView {
        try await DrawnView(RightPanel(model: model), width: RightPanel.width, height: 400, appearance)
    }

    @Test func numbersMoveNeitherMarksNorArrows() async throws {
        let model = try await makeModel()
        let before = try await draw(model)
        defer { before.close() }
        try model.show(Dictionary(uniqueKeysWithValues: paths.map { ($0, 1_234_567) }))
        let after = try await draw(model)
        defer { after.close() }
        for path in paths {
            for name in [path, "Filter by \(path)"] {
                #expect(try after.frameInPanel(name) == before.frameInPanel(name), "\(name)")
            }
            // The name begins where it did.
            let mark = try before.frameInPanel(path)
            let name = NSRect(x: mark.maxX, y: mark.minY, width: 24, height: mark.height)
            #expect(after.text(in: name).start == before.text(in: name).start, "\(path)")
        }
    }

    @Test func theNumbersEndInOneLineBeforeTheArrows() async throws {
        let numbers = ["Family": 1, "Italy": 21, "Italy > Rome": 0, "Places": 1_234_561, "Places > Portugal": 12_341]
        let drawn = try await draw(try await makeModel(numbers))
        defer { drawn.close() }
        let ends = try numbers.keys.map { drawn.ends(in: try drawn.endOfRow($0, width: 30)).end }
        #expect(try #require(ends.max()) - #require(ends.min()) <= 2, "\(ends)")
        // One that isn't known isn't 0.
        #expect(drawn.text(in: try drawn.endOfRow("Places > Portugal > Lisbon", width: 30)).pixels == 0)
        #expect(drawn.text(in: try drawn.endOfRow("Italy > Rome", width: 30)).pixels > 0)
    }

    @Test func aLongNameMakesRoomForTheNumber() async throws {
        let model = try await makeModel(["Family": 1_234_567, longPath: 1_234_567])
        let drawn = try await draw(model)
        defer { drawn.close() }
        // The rows before and after it are as far away as from any other.
        let places = try ["Places > Portugal > Lisbon", "Places > Portugal > Lisbon > Alfama", longPath, "Places > Portugal > Porto"]
            .map { try drawn.frameInPanel("Filter by \($0)").minY }
        #expect(places[3] - places[2] == places[1] - places[0] && places[2] - places[1] == places[1] - places[0])
        // The same number looks the same, whatever is before it.
        let (short, cut) = (try drawn.endOfRow("Family", width: 56), try drawn.endOfRow(longPath, width: 56))
        try #require(drawn.text(in: short).pixels > 100)
        #expect(drawn.text(in: cut).pixels == drawn.text(in: short).pixels)
        #expect(drawn.ends(in: cut) == drawn.ends(in: short))
        // A part of the name is left.
        let mark = try drawn.frameInPanel(longPath)
        #expect(drawn.text(in: NSRect(x: mark.maxX, y: mark.minY, width: 24, height: mark.height)).pixels > 0)
    }

    @Test func longNamesThatDifferAtTheEndStayApart() async throws {
        let (model, _) = try makeKeywordModel()
        let names = ["1", "W"].map { "2024-08-17 Summer holidays with the whole family \($0)" }
        try model.createKeywords(names.joined(separator: ","))
        model.expandsKeywordList = true
        await model.readKeywordTree()
        try model.show(Dictionary(uniqueKeysWithValues: names.map { ($0, 348_141) }))
        let drawn = try await draw(model)
        defer { drawn.close() }
        let pixels = try names.map { name in
            let mark = try drawn.frameInPanel(name)
            let end = try drawn.endOfRow(name, width: 56).minX
            return drawn.text(in: NSRect(x: mark.maxX, y: mark.minY, width: end - mark.maxX, height: mark.height)).pixels
        }
        try #require(pixels.allSatisfy { $0 > 100 })
        #expect(pixels[0] != pixels[1], "both look the same")
    }

    @Test(arguments: [longPath, "Places > \(Array(repeating: "Summer holidays", count: 9).joined(separator: " "))"])
    func theHighlightedKeywordShowsItsWholeName(path: String) async throws {
        let model = try await makeModel()
        try model.createKeywords(path)
        await model.readKeywordTree()
        try model.show([path: 1_234_567])
        func draw() async throws -> DrawnView {
            try await DrawnView(RightPanel(model: model), width: RightPanel.width, height: 560, .aqua)
        }
        let before = try await draw()
        defer { before.close() }
        model.keywordList.highlighted = try model.keywordID(path)
        let after = try await draw()
        defer { after.close() }
        for other in paths + [path] {
            #expect(try after.frameInPanel(other) == before.frameInPanel(other), "\(other)")
        }
        // All of its letters are below the list, on as many lines as they need.
        let rows = model.keywordList.rows
        let end = try before.frameInPanel(try #require(rows.last).path).maxY + 4
        let below = NSRect(x: 0, y: end, width: RightPanel.width, height: 560 - end)
        #expect(before.text(in: below).pixels == 0)
        #expect(after.background(in: below) == after.background(in: NSRect(x: 0, y: 0, width: 200, height: 10)))
        let name = try #require(rows.first { $0.path == path }).name
        let whole = try await DrawnView(Text(name).fixedSize(), width: 1_200, height: 40, .aqua)
        defer { whole.close() }
        let expected = Double(whole.text(in: NSRect(x: 0, y: 0, width: 1_200, height: 40)).pixels)
        let shown = Double(after.text(in: below).pixels)
        #expect(abs(shown / expected - 1) < 0.05, "\(shown) of \(expected) pixels")
    }

    /// - Parameter words: How often the name has the same words. Four of them need two lines
    ///   below the list, and twelve need more.
    @Test(arguments: [4, 12])
    func theWholeNameNeitherHidesNorMovesTheLastRow(words: Int) async throws {
        let (model, _) = try makeKeywordModel()
        let last = "Z" + String(repeating: " holidays", count: words)
        try model.createKeywords(((1...60).map { "K\($0)" } + [last]).joined(separator: ","))
        model.expandsKeywordList = true
        await model.readKeywordTree()
        let app = await HostedApp(model, size: NSSize(width: 1_200, height: 800))
        defer { app.close() }
        model.goToKeywordList()
        await waitUntil { app.isInKeywordList }
        let id = try model.keywordID(last)
        while model.keywordList.highlighted != id { try #require(model.moveInKeywordList(forward: true)) }
        await app.settle()
        let list = try app.panelList()
        let place = list.visibleRect
        try #require(place.minY > 500)
        let row = list.rect(ofRow: list.numberOfRows - 1)
        #expect(place.maxY >= row.maxY - 1, "\(place) \(row)")

        // The list only gets room back from a name with more than two lines.
        model.keywordList.highlighted = nil
        await app.settle()
        if words == 4 {
            #expect(list.visibleRect == place)
        }
    }

    @Test(arguments: [NSAppearance.Name.aqua, .darkAqua])
    func theNumberOfAKeywordIsGrayButReadable(appearance: NSAppearance.Name) async throws {
        let before = CountStyle.increasesContrast
        defer { CountStyle.increasesContrast = before }
        CountStyle.increasesContrast = { false }
        let model = try await makeModel(["Family": 888, "Italy": 888])
        model.keywordList.highlighted = try model.keywordID("Italy")
        func contrasts(_ path: String) async throws -> (name: Double, number: Double) {
            let drawn = try await draw(model, appearance)
            defer { drawn.close() }
            let mark = try drawn.frameInPanel(path)
            return (
                drawn.contrast(in: NSRect(x: mark.maxX, y: mark.minY, width: 30, height: mark.height)),
                drawn.contrast(in: try drawn.endOfRow(path, width: 30))
            )
        }
        let usual = try await contrasts("Family")
        #expect(usual.number >= 4.5)
        #expect(usual.number < 0.9 * usual.name, "it stands back behind the name")
        // White on a strong color, as the name.
        let highlighted = try await contrasts("Italy")
        #expect(highlighted.number >= 4)
        #expect(highlighted.number > 0.9 * highlighted.name)
        // The appearances of macOS for this can't be made while the setting is off, so only the
        // setting is pretended.
        CountStyle.increasesContrast = { true }
        let stronger = try await contrasts("Family")
        #expect(stronger.number > 0.95 * stronger.name)
    }

    @Test func aNewNumberKeepsMyPlaceInTheKeywordList() async throws {
        let names = (1...300).map { "K\(String(format: "%03d", $0))" }
        let (model, _) = try makeKeywordModel()
        try model.createKeywords(names.joined(separator: ","))
        model.expandsKeywordList = true
        await model.readKeywordTree()
        let app = await HostedApp(model, size: NSSize(width: 1_200, height: 800))
        defer { app.close() }
        model.goToKeywordList()
        await waitUntil { app.isInKeywordList }
        let id = try model.keywordID("K250")
        while model.keywordList.highlighted != id { try #require(model.moveInKeywordList(forward: true)) }
        await app.settle()
        let list = try app.panelList()
        let place = list.visibleRect
        try #require(place.minY > 1_000)
        func rowsInView() -> [ObjectIdentifier] {
            var rows: [ObjectIdentifier] = []
            list.enumerateAvailableRowViews { view, _ in rows.append(ObjectIdentifier(view)) }
            return rows
        }
        let rows = rowsInView()

        var counts = Dictionary(uniqueKeysWithValues: names.map { ($0, 1) })
        try model.show(counts)
        await app.settle()
        try #require(app.markValue("K250")?.contains("1 photo or video") == true)
        counts["K250"] = 1_234_567
        try model.show(counts)
        await app.settle()
        #expect(try app.markValue("K250")?.contains(1_234_567.formatted()) == true)

        let moved = abs(list.visibleRect.minY - place.minY) * app.window.backingScaleFactor
        #expect(moved < 0.5, "\(place) \(list.visibleRect)")
        #expect(rowsInView() == rows, "no row was made again")
        #expect(model.keywordList.highlighted == id && app.isInKeywordList)
    }

    @Test func voiceOverReadsTheNumberInTheKeywordList() async throws {
        let model = try await makeModel(["Family": 348_141, "Italy": 1, "Italy > Rome": 0])
        model.showsRightPanel = true
        let app = await HostedApp(model, size: NSSize(width: 1_200, height: 800))
        defer { app.close() }
        try model.select(["beach.jpg", "sunset.jpg"])
        let number = "\(348_141.formatted()) photos and videos in the whole library"
        await waitUntil { (try? app.markValue("Family"))?.contains("On all 2") == true }
        #expect(try app.markValue("Family") == "\(number), On all 2 photos and videos")
        #expect(try app.markValue("Places > Portugal > Porto") == "On none of 2 photos and videos", "not counted yet")
        // The arrow keys say the same.
        #expect(model.moveInKeywordList(forward: true))
        #expect(model.spokenText?.text == "Family, \(number), On all 2 photos and videos, 1 of \(paths.count)")
        // The name of a keyword is read once, and its number too.
        let read = try app.panelElements().compactMap { $0.value(forKey: "accessibilityValue") as? String }
        #expect(!read.contains("Family") && !read.contains(348_141.formatted()))
        #expect(KeywordText.tooltip(for: try #require(model.keywordList.rows.first { $0.path == "Italy > Rome" }), count: 0)
            == "Italy > Rome\n0 photos and videos in the whole library")
        #expect(KeywordText.tooltip(for: try #require(model.keywordList.rows.first), count: nil) == "Family")
    }
}
#endif
