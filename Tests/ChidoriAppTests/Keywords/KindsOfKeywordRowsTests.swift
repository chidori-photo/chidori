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
        let starts = try [
            "Keywording", "New keyword boa", "Boats", "Keywords of 2", "Boats, on 1 of 2", "Italy > Rome, on",
            "Recent Keywords", "Add Boats", "Keyword for Shift-K", "Keyword List",
        ].map { drawn.text(in: try drawn.frameInPanel($0)).start }
        #expect(try #require(starts.max()) - #require(starts.min()) <= 2, "\(starts)")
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
}
#endif
