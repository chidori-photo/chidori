// Scenarios: features/labeling/keyword-list.feature
#if DEBUG
import AppKit
import SwiftUI
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

private let threePhotos = ["beach.jpg", "sunset.jpg", "forest.jpg"]
private let longName = "2024-08-17 Summer holidays with the whole family"
private let paths = ["Boats", "Family", "Italy", "Italy > Rome", longName]

/// The panel with nothing but the Keyword List. All three photos have Family, and one has Rome.
@MainActor
private func makeModel(selecting names: [String] = threePhotos) async throws -> (AppModel, KeywordCatalogProbe) {
    let (model, probe) = try makeKeywordModel()
    try model.createKeywords("Boats, \(longName)")
    model.expandsKeywording = false
    model.expandsRecentKeywords = false
    model.expandsKeywordList = true
    model.showsRightPanel = true
    await model.readKeywordTree()
    model.keywordList.setOpen(true, try model.keywordID("Italy"))
    try model.select(names)
    await model.readKeywords(of: model.itemsForKeywords)
    return (model, probe)
}

private let looks: [(NSAppearance.Name, ColorSchemeContrast)] = [
    (.aqua, .standard), (.darkAqua, .standard), (.aqua, .increased), (.darkAqua, .increased),
]

extension WindowTests {
    private func draw(
        _ model: AppModel, _ look: (appearance: NSAppearance.Name, contrast: ColorSchemeContrast) = looks[0],
        isInFront: Bool = true
    ) async throws -> DrawnView {
        try await DrawnView(
            rows(of: model, look.contrast), width: RightPanel.width, height: 400, look.appearance, isInFront: isInFront)
    }

    /// `colorSchemeContrast` can't be set. SwiftUI has another one for tests and previews, but the rows
    /// of a `List` get theirs from macOS. So with Increase Contrast, they are drawn without the list.
    @ViewBuilder
    private func rows(of model: AppModel, _ contrast: ColorSchemeContrast) -> some View {
        if contrast == .increased {
            VStack(alignment: .leading, spacing: 4) { KeywordListSection(model: model) }
                .padding(16)
                .environment(\._colorSchemeContrast, contrast)
        } else {
            RightPanel(model: model)
        }
    }

    @Test func eachKeywordHasACheckboxWithTheStateOfThePhotos() async throws {
        let (model, _) = try await makeModel()
        let app = await HostedApp(model, size: NSSize(width: 1_200, height: 800))
        defer { app.close() }
        #expect(try paths.map { try app.keywordBox($0).state } == ["unchecked", "checked", "unchecked", "mixed", "unchecked"])
        #expect(try app.keywordBox("Family").label.hasPrefix("Family, On all 3 photos and videos"))
        #expect(try app.keywordBox("Italy > Rome").label.hasPrefix("Italy > Rome, On 1 of 3 photos and videos"))
        let inside = "Italy, On none of 3 photos and videos, but 1 of them has a keyword inside it"
        #expect(try app.keywordBox("Italy").label.hasPrefix(inside))
        #expect(try app.keywordBox("Italy").label.hasSuffix(", open"))
        #expect(try app.keywordBox("Boats").help == "Add Boats, or remove it if all have it (Return)")
        #expect(try app.keywordBox("Italy > Rome").spokenNames == ["Rome", "Italy > Rome"])
        // Each of them once, although a button of AppKit has two halves.
        let boxes = ExposedElement.rows(of: try app.panelList()).flatMap(\.all).filter { $0.role == "AXCheckBox" }
        #expect(boxes.map(\.text).sorted() == (try paths.map { try app.keywordBox($0).label }).sorted())

        // For a single photo, the state says it all.
        try model.select(["sunset.jpg"])
        await model.readKeywords(of: model.itemsForKeywords)
        await app.settle()
        #expect(try app.keywordBox("Family").state == "checked")
        #expect(try !app.keywordBox("Family").label.contains("Added"))
    }

    @Test func aClickOnTheDashGivesItToAllAndTheNextOneTakesItAway() async throws {
        let (model, _) = try await makeModel()
        let app = await HostedApp(model, size: NSSize(width: 1_200, height: 800))
        defer { app.close() }
        for (state, count) in [("mixed", 3), ("checked", 0)] {
            let box = try app.keywordBox("Italy > Rome")
            #expect(box.state == state)
            box.press()
            await model.newestChange?.value
            #expect(try model.savedKeywords(of: threePhotos).filter { $0.contains("Italy > Rome") }.count == count)
            await waitUntil { model.selectionKeywordsRevision == model.keywordRevision }
            await app.settle()
        }
        #expect(try app.keywordBox("Italy > Rome").state == "unchecked")
        await model.takeBack(.undo).value
        #expect(try model.savedKeywords(of: threePhotos).allSatisfy { $0.contains("Italy > Rome") })
    }

    enum Unusable: CaseIterable {
        case nothingSelected, onlyUnsupported, tooMany, notRead
    }

    /// An empty box that is off must not look like one that says that no photo has the keyword.
    @Test(arguments: Unusable.allCases)
    func boxesThatAreOffSayWhy(why: Unusable) async throws {
        let (model, probe) = try await makeModel(selecting: why == .onlyUnsupported ? ["notes.xyz"] : [])
        let reason: String
        switch why {
        case .nothingSelected: reason = KeywordText.selectFirst
        case .onlyUnsupported: reason = KeywordText.cantGetKeywords
        case .tooMany:
            model.selection = MediaSelection(Set(1...Int64(AppModel.labelLimit + 1)), activeID: 1)
            reason = KeywordText.tooMany
        case .notRead:
            probe.setFails(true)
            try model.select(["beach.jpg"])
            await model.readKeywords(of: model.itemsForKeywords)
            reason = KeywordText.notRead
        }
        let app = await HostedApp(model, size: NSSize(width: 1_200, height: 800))
        defer { app.close() }
        for path in paths {
            let box = try app.keywordBox(path)
            #expect(!box.isOn, "\(path)")
            #expect(box.help == reason, "\(path)")
            // What nobody knows isn't called unchecked.
            #expect(box.state == (why == .onlyUnsupported ? "unchecked" : "not known"), "\(path)")
            box.press()
            #expect(model.keywordError == nil, "\(path)")
        }

        let off = try await draw(model)
        defer { off.close() }
        try model.select(["harbor.jpg"])
        probe.setFails(false)
        await model.readKeywords(of: model.itemsForKeywords)
        let on = try await draw(model)
        defer { on.close() }
        for path in paths {
            #expect(off.contrast(in: try off.keywordBox(path)) < 1.5, "\(path)")
            #expect(on.contrast(in: try on.keywordBox(path)) >= 3, "\(path)")
            #expect(try off.keywordBox(path) == on.keywordBox(path), "\(path)")
        }
    }

    /// Otherwise all boxes in view would get pale and strong again each time I go to the next photo.
    @Test func theBoxesDoNotFlickerWhenIGoToAnotherPhoto() async throws {
        let (model, probe) = try await makeModel(selecting: ["beach.jpg"])
        let list = model.keywordList
        let (moment, end) = AsyncStream.makeStream(of: Void.self)
        let waits = WaitCounter()
        list.wait = {
            waits.count($0)
            for await _ in moment { break }
        }
        let app = await HostedApp(model, size: NSSize(width: 1_200, height: 800))
        defer { app.close() }
        let before = try #require(list.marks)
        let saved = try model.savedKeywords(of: threePhotos)
        let gate = AppTestGate()
        defer { gate.open() }
        probe.blockNextRead(with: gate)
        // Going on quickly doesn't make the moment longer.
        for name in ["sunset.jpg", "forest.jpg"] {
            try await app.select(name)
            #expect(list.marks == nil && list.boxMarks == before, "\(name)")
        }
        // Once, for a tenth of a second.
        #expect(waits.durations == [.milliseconds(100)])
        #expect(try app.keywordBox("Family").isOn)
        // It is about the photo before, so a click changes nothing.
        try app.keywordBox("Family").press()
        await model.newestChange?.value
        #expect(model.keywordError == .marksNotRead)
        #expect(try model.savedKeywords(of: threePhotos) == saved)

        end.yield()
        await waitUntil { list.boxMarks == nil }
        await app.settle()
        #expect(try !app.keywordBox("Family").isOn)
        #expect(try app.keywordBox("Family").help == KeywordText.stillReading)
        #expect(try app.keywordBox("Family").state == "not known")
        gate.open()
        await waitUntil { list.marks != nil }
        await app.settle()
        #expect(try app.keywordBox("Family").isOn && app.keywordBox("Family").state == "checked")

        // Without a photo, there is nothing to wait for.
        model.selectItem(nil)
        #expect(list.boxMarks == nil)
    }

    /// The end of the moment after one photo must not cut off the one after the next.
    @Test func eachPhotoHasAMomentOfItsOwn() async throws {
        let (model, _) = try await makeModel(selecting: ["beach.jpg"])
        let list = model.keywordList
        let gates = [AppTestGate(), AppTestGate()]
        defer { gates.forEach { $0.open() } }
        let waits = WaitCounter()
        list.wait = {
            await gates[waits.count($0) - 1].wait()
        }
        for name in ["sunset.jpg", "forest.jpg"] {
            model.selectItem(try #require(model.folderContents?.items.first { $0.displayName == name }).id)
            await waitUntil { waits.durations.count == (name == "sunset.jpg" ? 1 : 2) }
            if name == "sunset.jpg" { await model.readKeywords(of: model.itemsForKeywords) }
        }
        try #require(list.marks == nil && list.boxMarks != nil)
        gates[0].open()
        for _ in 0..<20 { await waitUntilMainThreadIsIdle() }
        #expect(list.boxMarks != nil)
        gates[1].open()
        await waitUntil { list.boxMarks == nil }
    }

    @Test(arguments: looks)
    func theStatesDifferWithoutColor(appearance: NSAppearance.Name, contrast: ColorSchemeContrast) async throws {
        let (model, _) = try await makeModel()
        for isInFront in [true, false] {
            let drawn = try await draw(model, (appearance, contrast), isInFront: isInFront)
            defer { drawn.close() }
            let boxes = try ["Family", "Italy", "Italy > Rome", "Boats"].map { try drawn.keywordBox($0) }
            #expect(Set(boxes.map { drawn.pixels(in: $0) }).count == 4)
            for box in boxes { #expect(drawn.contrast(in: box) >= 3, "\(box)") }
            // The same ones have the same look, whatever their name is.
            #expect(try drawn.pixels(in: drawn.keywordBox(longName)) == drawn.pixels(in: boxes[3]))
            #expect(drawn.coloredHeights() == [])
        }
    }

    /// Blue on blue would be hard to see.
    @Test(arguments: looks)
    func theBoxOfTheHighlightedKeywordIsClear(appearance: NSAppearance.Name, contrast: ColorSchemeContrast) async throws {
        let (model, _) = try await makeModel()
        for path in ["Family", "Italy", "Italy > Rome", "Boats"] {
            model.keywordList.highlighted = try model.keywordID(path)
            let drawn = try await draw(model, (appearance, contrast))
            defer { drawn.close() }
            let box = try drawn.keywordBox(path)
            #expect(drawn.contrast(in: box) >= 3, "\(path)")
            // As its name, and not black as the others in light mode.
            #expect(drawn.pixels(in: box).contains(.init(red: 255, green: 255, blue: 255)), "\(path)")
        }
    }

    @Test func theNameHasTheRoomOfTheArrow() async throws {
        let (model, _) = try await makeModel()
        model.keywordList.photoCounts = Dictionary(uniqueKeysWithValues: try paths.map { (try model.keywordID($0), 348_141) })
        let app = await HostedApp(model, size: NSSize(width: 1_200, height: 800))
        defer { app.close() }
        #expect(try !app.panelTexts().contains { $0.hasPrefix("Filter by") })
        // As high as before, also with a long name.
        let list = try app.panelList()
        let heights = try paths.map { path in
            let box = list.convert(app.window.convertFromScreen(try app.keywordBox(path).frame), from: nil)
            return list.rect(ofRow: list.row(at: NSPoint(x: box.midX, y: box.midY))).height
        }
        #expect(heights == Array(repeating: 24, count: paths.count))

        let drawn = try await draw(model)
        defer { drawn.close() }
        for path in paths {
            let box = try drawn.keywordBox(path)
            // The numbers end where the arrows did, about 16 points before the edge of the panel.
            let end = NSRect(x: RightPanel.width - 34, y: box.minY, width: 18, height: box.height)
            #expect(drawn.text(in: end).pixels > 0, "\(path)")
        }
    }
}

/// The list waits in a task of its own.
private final class WaitCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var asked: [Duration] = []
    var durations: [Duration] { lock.withLock { asked } }
    @discardableResult
    func count(_ duration: Duration) -> Int {
        lock.withLock {
            asked.append(duration)
            return asked.count
        }
    }
}
#endif
