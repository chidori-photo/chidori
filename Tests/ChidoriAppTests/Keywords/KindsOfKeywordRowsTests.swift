// Scenarios: features/labeling/keywording-panel.feature
#if DEBUG
import AppKit
import SwiftUI
import Testing
import ChidoriDomain
@testable import ChidoriApp

/// What the panel looks like, measured in pictures of it.
extension WindowTests {
    /// Both photos have Family. One of them has Boats and Rome, and Boats was used last.
    private func makeModel() async throws -> AppModel {
        let (model, _) = try makeKeywordModel()
        try model.select(["beach.jpg"])
        await model.addKeywords("Boats")
        try model.select(["beach.jpg", "sunset.jpg"])
        await model.readKeywords(of: model.itemsForKeywords)
        return model
    }

    private func draw(_ model: AppModel, _ appearance: NSAppearance.Name) async throws -> DrawnView {
        try await DrawnView(RightPanel(model: model), width: RightPanel.width, height: 700, appearance)
    }

    @Test(arguments: [NSAppearance.Name.aqua, .darkAqua])
    func theThreeKindsOfKeywordsDifferWithoutReadingThem(appearance: NSAppearance.Name) async throws {
        let model = try await makeModel()
        model.chooseKeyword(.existing(try model.keywordID("Family")))
        model.keywordEntry.text = "boa"
        let drawn = try await draw(model, appearance)
        defer { drawn.close() }
        let offered = try drawn.frameInPanel("Boats")
        let onPhotos = try drawn.frameInPanel("Boats, on 1 of 2 photos and videos")
        let recent = try drawn.frameInPanel("Add Boats")
        try #require(offered.maxY < onPhotos.minY && onPhotos.maxY < recent.minY)
        let heading = try drawn.frameInPanel("Keywording")

        // Only what is offered is on the area.
        let panel = try #require(drawn.background(in: heading))
        let area = try #require(drawn.background(in: offered))
        #expect(area.contrast(to: panel) >= 1.07, "\(area.contrast(to: panel)), too little to see")
        #expect(drawn.background(in: try drawn.frameInPanel("New keyword boa")) == drawn.background(in: offered))
        #expect(drawn.background(in: onPhotos) == panel)
        #expect(drawn.background(in: recent) == panel)

        // The word is the same three times. Bold letters have more pixels.
        func pixels(_ frame: NSRect) -> Double {
            var word = frame
            word.size.width = 50
            return Double(drawn.text(in: word).pixels)
        }
        #expect(pixels(onPhotos) > 1.15 * pixels(offered))
        #expect(pixels(onPhotos) > 1.15 * pixels(recent))

        // The letters themselves begin a little after their own edge.
        for names in [
            // After their triangles, as in the sidebar.
            ["Keywording", "Recent Keywords", "Keyword List"],
            ["New keyword boa", "Boats", "Keywords of 2", "Boats, on 1 of 2", "Italy > Rome, on", "Add Boats",
             "Keyword for Shift-K"],
        ] {
            let starts = try names.map { drawn.text(in: try drawn.frameInPanel($0)).start }
            #expect(try #require(starts.max()) - #require(starts.min()) <= 2, "\(starts)")
        }
        #expect(drawn.coloredHeights() == [])
    }

    @Test(arguments: [NSAppearance.Name.aqua, .darkAqua])
    func onlyTheRowThatReturnActsOnIsBlue(appearance: NSAppearance.Name) async throws {
        let model = try await makeModel()
        model.keywordEntry.text = "rom"
        try #require(model.keywordSuggestions?.options.map(\.path) == ["Italy > Rome"])
        _ = model.moveInKeywordOptions(forward: true)
        let drawn = try await draw(model, appearance)
        defer { drawn.close() }
        let heights = drawn.coloredHeights()
        let row = try drawn.frameInPanel("Italy > Rome")
        try #require(!heights.isEmpty)
        #expect(heights.allSatisfy { (row.minY - 1...row.maxY + 1).contains($0) })
    }

    @Test(arguments: [NSAppearance.Name.aqua, .darkAqua])
    func answersHaveAShapeThatTheQuestionLacks(appearance: NSAppearance.Name) async throws {
        let model = try await makeModel()
        model.keywordEntry.text = "Travel > Rome"
        model.addKeywordText()
        await waitUntil { model.keywordQuestions != nil }
        let drawn = try await draw(model, appearance)
        defer { drawn.close() }
        let question = try #require(drawn.background(in: drawn.frameInPanel("“Rome” already exists")))
        #expect(question != drawn.background(in: try drawn.frameInPanel("Keywording")))
        for answer in ["Move Italy > Rome", "Create a second one"] {
            let frame = try drawn.frameInPanel(answer)
            let shape = try #require(drawn.background(in: frame))
            #expect(shape.contrast(to: question) >= 1.07, "\(answer): \(shape.contrast(to: question)), too little to see")
        }
        // Two shapes and not one.
        let (first, second) = (try drawn.frameInPanel("Move Italy > Rome"), try drawn.frameInPanel("Create a second one"))
        try #require(second.minY - first.maxY >= 2)
        let between = NSRect(x: first.minX, y: first.maxY + 0.5, width: first.width, height: second.minY - first.maxY - 1)
        #expect(drawn.background(in: between) == question)
    }

    @Test func thePanelSaysWhatAllOfThePhotosAlreadyHave() async throws {
        let model = try await makeModel()
        model.keywordEntry.text = "Family"
        let drawn = try await draw(model, .aqua)
        defer { drawn.close() }
        #expect(drawn.textsInPanel().contains { $0.text == "All of them already have “Family”." })
    }

    @Test func thePanelSaysWhyTheChosenSuggestionIsGone() async throws {
        let model = try await makeModel()
        try model.select(["harbor.jpg"])
        await model.readKeywords(of: model.itemsForKeywords)
        // Without a new keyword or another suggestion, nothing else is on the area.
        model.keywordEntry.text = "Italy >"
        _ = model.moveInKeywordOptions(forward: true)
        try #require(model.keywordEntry.highlighted?.path == "Italy > Rome")
        try model.select(["beach.jpg"])
        await model.readKeywords(of: model.itemsForKeywords)
        for text in ["Italy >", "Rome"] {
            if text == "Rome" {
                // Typed in full, the name has a line that says the same.
                try model.select(["harbor.jpg"])
                await model.readKeywords(of: model.itemsForKeywords)
                model.keywordEntry.text = text
                _ = model.moveInKeywordOptions(forward: true)
                try model.select(["beach.jpg"])
                await model.readKeywords(of: model.itemsForKeywords)
            }
            let drawn = try await draw(model, .aqua)
            defer { drawn.close() }
            // Each view that has the text in it finds it once more.
            let line = "Already has “Italy > Rome”."
            let frames = Set(drawn.textsInPanel(named: line).map { "\($0)" })
            #expect(frames.count == 1, "\(text): \(frames)")
        }
    }

    /// Otherwise the second line of a place looks as if it began with a sign of its own.
    @Test func thePanelBeginsNoLineOfAPlaceWithItsSign() async throws {
        let (model, _) = try makeKeywordModel()
        // The names inside others begin with an upright line. The sign has nothing like it.
        let place = "Places > Portugal > Lisbon > Evora"
        try model.select(["beach.jpg"])
        await model.addKeywords(place)
        try model.select(["beach.jpg", "sunset.jpg"])
        await model.readKeywords(of: model.itemsForKeywords)
        model.keywordEntry.text = "evo"
        let drawn = try await draw(model, .aqua)
        defer { drawn.close() }
        for row in [place, "\(place), on 1 of 2", "Add \(place)"] {
            let frame = try drawn.frameInPanel(row)
            try #require(frame.height > 30, "\(row) needs two lines")
            func firstLetter(_ line: NSRect) -> Double {
                let start = drawn.text(in: line).start
                return Double(drawn.text(in: NSRect(x: start, y: line.minY, width: 1.5, height: line.height)).pixels)
            }
            let half = NSRect(x: frame.minX, y: frame.minY, width: frame.width, height: frame.height / 2)
            #expect(firstLetter(half.offsetBy(dx: 0, dy: half.height)) > 0.7 * firstLetter(half), "\(row)")
        }
    }

    /// The one that all photos have is marked, and as easy to read and in the same place as before.
    @Test(arguments: [NSAppearance.Name.aqua, .darkAqua])
    func aRecentKeywordThatAllPhotosHaveHasACheckMark(appearance: NSAppearance.Name) async throws {
        let model = try await makeModel()
        // Each a little longer, from one that surely has room on one line to one that hasn't.
        // Some in between have it only if the mark doesn't keep its own.
        let places = (0..<8).map { "Places > Coast > Lighthou" + String(repeating: "i", count: 2 * $0) }
        try model.select(["beach.jpg"])
        await model.addKeywords(places.joined(separator: ", "))
        try model.select(["beach.jpg", "sunset.jpg"])
        await model.readKeywords(of: model.itemsForKeywords)
        func look() async throws -> (heights: [CGFloat], mark: Double, contrast: Double) {
            let drawn = try await DrawnView(RightPanel(model: model), width: RightPanel.width, height: 1_600, appearance)
            defer { drawn.close() }
            let row = try drawn.frameInPanel("Add Boats")
            // Between the name and the key.
            let middle = NSRect(x: row.midX, y: row.minY, width: row.maxX - 27 - row.midX, height: row.height)
            return (
                try places.map { try drawn.frameInPanel("Add \($0)").height },
                Double(drawn.text(in: middle).pixels), drawn.contrast(in: row)
            )
        }
        let before = try await look()
        #expect(before.mark == 0)
        #expect(before.contrast >= 4.5)
        // Otherwise, the names don't show below whether the mark keeps its room.
        try #require(before.heights.contains { $0 < 30 } && before.heights.contains { $0 > 30 })
        try model.select(["beach.jpg"])
        await model.readKeywords(of: model.itemsForKeywords)
        let after = try await look()
        #expect(after.mark > 0)
        #expect(after.contrast >= 4.5)
        #expect(after.heights == before.heights)
    }

    @Test(arguments: [NSAppearance.Name.aqua, .darkAqua])
    func thePanelShowsWhichRowsCantBeUsed(appearance: NSAppearance.Name) async throws {
        let model = try await makeModel()
        model.startChoosingKeyword()
        model.keywordEntry.text = "Family"
        model.takeKeywordText()
        await model.newestChange?.value
        let rows = ["Add Boats", "Add or Remove Family", "Remove Family", "Add Italy > Rome to All 2"]
        func contrasts() async throws -> [Double] {
            let drawn = try await draw(model, appearance)
            defer { drawn.close() }
            return try rows.map { drawn.contrast(in: try drawn.frameInPanel($0)) }
        }
        let usable = try await contrasts()
        #expect(usable.allSatisfy { $0 >= 4.5 }, "\(usable)")
        model.refusedChanges.readCount = 1
        try #require(!model.canChangePhotos)
        for (row, (before, now)) in zip(rows, zip(usable, try await contrasts())) {
            #expect(now < 0.6 * before, "\(row): \(now)")
        }
    }
}
#endif
