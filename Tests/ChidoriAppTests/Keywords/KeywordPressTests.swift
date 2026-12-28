// Scenarios: features/labeling/keyword-list.feature
#if DEBUG
import AppKit
import SwiftUI
import Testing
import ChidoriDomain
@testable import ChidoriApp

private let photos = ["beach.jpg", "sunset.jpg", "forest.jpg", "harbor.jpg"]

/// The panel with the Keyword List in a window that takes clicks. Italy is open. Beach has Rome and
/// Family, Harbor nothing, and the others have Family.
@MainActor
private func openList(selecting names: [String]) async throws -> HostedApp {
    let (model, _) = try makeKeywordModel()
    try model.createKeywords("Boats")
    model.expandsKeywordList = true
    model.expandsKeywording = false
    model.expandsRecentKeywords = false
    model.showsRightPanel = true
    await model.readKeywordTree()
    model.keywordList.setOpen(true, try model.keywordID("Italy"))
    try model.select(names)
    let app = await HostedApp(model, size: NSSize(width: 1_200, height: 800))
    await app.openForClicks()
    await app.showNewMarks()
    app.window.makeFirstResponder(try app.grid())
    return app
}

private extension HostedApp {
    /// Waits until the boxes are about the selected photos as they are now.
    func showNewMarks() async {
        await model.newestChange?.value
        await waitUntil {
            self.model.itemsForKeywords.isEmpty
                || self.model.keywordList.marks != nil && self.model.selectionKeywordsRevision == self.model.keywordRevision
        }
        await settle()
    }

    /// What draws the box.
    func checkbox(of path: String) throws -> NSButton {
        let frame = try keywordBox(path).frame
        return try #require(views(NSButton.self, in: try panelList()).first {
            window.convertToScreen($0.convert($0.bounds, to: nil)) == frame
        })
    }

    func mouse(_ type: NSEvent.EventType, at point: NSPoint) async throws {
        window.sendEvent(try keywordMouseEvent(type, at: point))
        await settle()
    }

    /// Sends a key as macOS does, which asks what the current event is.
    func send(_ type: NSEvent.EventType, _ characters: String, _ code: UInt16, isRepeat: Bool = false) async throws {
        let event = try #require(NSEvent.keyEvent(
            with: type, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, characters: characters,
            charactersIgnoringModifiers: characters, isARepeat: isRepeat, keyCode: code))
        NSApplication.shared.setValue(event, forKey: "currentEvent")
        window.sendEvent(event)
        NSApplication.shared.setValue(nil, forKey: "currentEvent")
        await model.newestChange?.value
        await settle()
    }
}

/// What happens while the mouse button is down.
enum WhilePressing: CaseIterable {
    case nothing, otherPhoto, onePhotoMore, loupe, sameKeyword, otherKeyword
}

extension WindowTests {
    /// Without this, the box of Beach would lose Rome, although I pressed on an empty box to add it
    /// to Sunset.
    @Test(arguments: WhilePressing.allCases, [false, true])
    func aPressIsAboutWhatISawWhenItBegan(event: WhilePressing, comesBack: Bool) async throws {
        let start = event == .loupe ? ["sunset.jpg", "harbor.jpg"] : ["sunset.jpg"]
        let app = try await openList(selecting: start)
        defer { app.close() }
        let model = app.model
        let box = try app.point(.box, of: "Italy > Rome")
        try #require(try app.keywordBox("Italy > Rome").state == "unchecked")
        try await app.mouse(.leftMouseDown, at: box)
        if comesBack { try await app.mouse(.leftMouseDragged, at: NSPoint(x: box.x, y: box.y - 60)) }
        switch event {
        case .nothing: break
        case .otherPhoto: try model.select(["beach.jpg"])
        case .onePhotoMore: try model.select(["sunset.jpg", "forest.jpg"])
        case .loupe: model.openLoupe()
        case .sameKeyword: model.changeSelectedKeyword(.add([.existing(try model.keywordID("Italy > Rome"))]))
        case .otherKeyword: model.changeSelectedKeyword(.add([.existing(try model.keywordID("Boats"))]))
        }
        await app.showNewMarks()
        let before = try model.savedKeywords(of: photos)
        let step = model.newestChange
        if comesBack { try await app.mouse(.leftMouseDragged, at: box) }
        #expect(model.newestChange == step, "nothing happens before I let go")
        try await app.mouse(.leftMouseUp, at: box)
        await model.newestChange?.value
        let after = try model.savedKeywords(of: photos)
        switch event {
        case .nothing, .otherKeyword:
            #expect(after[1].contains("Italy > Rome") && model.keywordError == nil)
            #expect([after[0], after[2], after[3]] == [before[0], before[2], before[3]])
        case .otherPhoto, .onePhotoMore, .loupe:
            #expect(after == before)
            #expect(model.keywordError == .notAdded(["Rome"], .selectionChanged))
        case .sameKeyword:
            #expect(after == before)
            #expect(model.keywordError == .notAdded(["Rome"], .keywordsChanged))
        }
        // The box says what the photos have, and not what the click wanted.
        await app.showNewMarks()
        app.expectKeyboard(in: try app.largePhoto ?? app.grid())
        let isChecked = event != .onePhotoMore && event != .loupe
        #expect(try app.keywordBox("Italy > Rome").state == (isChecked ? "checked" : "unchecked"))
        #expect(try app.checkbox(of: "Italy > Rome").state == (isChecked ? .on : .off), "and it looks like that")
    }

    @Test func aPressThatEndsBesideTheBoxDoesNothing() async throws {
        let app = try await openList(selecting: ["sunset.jpg"])
        defer { app.close() }
        let model = app.model
        let (box, before) = (try app.point(.box, of: "Boats"), try model.savedKeywords(of: photos))
        try await app.mouse(.leftMouseDown, at: box)
        try await app.mouse(.leftMouseDragged, at: NSPoint(x: box.x, y: box.y - 60))
        try await app.mouse(.leftMouseUp, at: NSPoint(x: box.x, y: box.y - 60))
        await model.newestChange?.value
        #expect(try model.savedKeywords(of: photos) == before && model.keywordError == nil)

        // VoiceOver has no mouse that goes down. Its press is about the photo of now.
        try model.select(["harbor.jpg"])
        await app.showNewMarks()
        try app.keywordBox("Boats").press()
        await model.newestChange?.value
        #expect(try model.savedKeywords(of: photos) == before.dropLast() + [["Boats"]])
    }

    /// macOS gives buttons the click that brings a window to the front, too.
    @Test func aClickThatBringsTheWindowToTheFrontIsAPressLikeAnyOther() async throws {
        let app = try await openList(selecting: ["sunset.jpg"])
        defer { app.close() }
        let model = app.model
        let box = try app.point(.box, of: "Boats")
        for changesSelection in [true, false] {
            app.window.isInFront = false
            await app.settle()
            let before = try model.savedKeywords(of: photos)
            try await app.mouse(.leftMouseDown, at: box)
            app.window.isInFront = true
            if changesSelection { try model.select(["harbor.jpg"]) }
            await app.showNewMarks()
            try await app.mouse(.leftMouseUp, at: box)
            await model.newestChange?.value
            if changesSelection {
                #expect(try model.savedKeywords(of: photos) == before)
                #expect(model.keywordError == .notAdded(["Boats"], .selectionChanged))
            } else {
                #expect(try model.savedKeywords(of: photos) == before.dropLast() + [["Boats"]])
            }
        }
    }

    /// The keywords of the next photo can take long to read. The box is off then, but I pressed it
    /// before that.
    @Test func aPressThatEndsWhileTheBoxIsOffSaysWhy() async throws {
        let app = try await openList(selecting: ["sunset.jpg"])
        defer { app.close() }
        let model = app.model
        let box = try app.point(.box, of: "Boats")
        let before = try model.savedKeywords(of: photos)
        try await app.mouse(.leftMouseDown, at: box)
        model.selectItem(nil)
        await app.settle()
        try #require(try !app.keywordBox("Boats").isOn)
        try await app.mouse(.leftMouseUp, at: box)
        await model.newestChange?.value
        #expect(model.keywordError == .notAdded(["Boats"], .selectionChanged))
        #expect(try model.savedKeywords(of: photos) == before)
    }

    /// Whether Tab gets there can't be tried: AppKit asks the settings of the whole Mac for that.
    @Test func spacePressesTheBoxThatHasTheKeyboardOnce() async throws {
        try PretendApplication.install()
        PretendApplication.hasKeyboardNavigation = true
        defer { PretendApplication.hasKeyboardNavigation = false }
        let app = try await openList(selecting: ["harbor.jpg"])
        defer { app.close() }
        let model = app.model
        let box = try app.checkbox(of: "Boats")
        try #require(app.window.makeFirstResponder(box))
        for keywords in [["Boats"], []] {
            for isRepeat in [false, true, true] { try await app.send(.keyDown, " ", 49, isRepeat: isRepeat) }
            try await app.send(.keyUp, " ", 49)
            #expect(try model.savedKeywords(of: ["harbor.jpg"]) == [keywords])
            await app.showNewMarks()
            #expect(app.window.firstResponder === box, "the keyboard stays")
        }
    }

    /// A change may only reach the photos that were selected when the press began, and only do what
    /// the box showed then, whatever happens until I let go.
    @Test(arguments: 1...3 as ClosedRange<UInt64>)
    func whateverHappensDuringAPressItDoesWhatTheBoxShowed(seed: UInt64) async throws {
        let app = try await openList(selecting: ["sunset.jpg"])
        defer { app.close() }
        let model = app.model
        var random = Seeded(state: seed)
        let paths = ["Boats", "Family", "Italy > Rome"]
        var (changedCount, refusedCount) = (0, 0)
        for round in 1...25 {
            if model.loupe != nil { model.closeLoupe() }
            try model.select(photos.shuffled(using: &random).prefix(.random(in: 1...3, using: &random)).map { $0 })
            await app.showNewMarks()
            let path = try #require(paths.randomElement(using: &random))
            let id = try model.keywordID(path)
            let point = try app.point(.box, of: path)
            let (itemIDs, state) = (model.itemsForKeywords, try app.keywordBox(path).state)
            try await app.mouse(.leftMouseDown, at: point)
            var steps: [Int] = []
            for _ in 0..<Int.random(in: 0...3, using: &random) {
                steps.append(.random(in: 0...5, using: &random))
                switch steps.last {
                case 0: try model.select([try #require(photos.randomElement(using: &random))])
                case 1: model.toggleItem(try #require(model.folderContents?.items.first { $0.displayName == photos[0] }).id)
                case 2: if model.loupe == nil { model.openLoupe() } else { model.closeLoupe() }
                case 3: await model.takeBack(.undo).value
                case 4: model.changeSelectedKeyword(.add([.existing(id)]))
                default: model.changeSelectedKeyword(.remove(id))
                }
                // Sometimes the next thing happens before the panel has read the keywords.
                if Bool.random(using: &random) { await app.showNewMarks() }
            }
            await model.newestChange?.value
            let ids = try photos.map { name in try #require(model.folderContents?.items.first { $0.displayName == name }).id }
            let before = try ids.map(model.savedKeywords(ofItem:))
            let isSame = model.itemsForKeywords == itemIDs
            let marks = model.keywordList.marks
            let isRemoving = state == "checked"
            model.keywordError = nil
            app.window.sendEvent(try app.keywordMouseEvent(.leftMouseUp, at: point))
            let error = model.keywordError
            await model.newestChange?.value
            let after = try ids.map(model.savedKeywords(ofItem:))
            let text = "round \(round): \(path), \(state), steps \(steps)"
            if isSame, let marks, (marks.mark(of: id) == .onAll) == isRemoving {
                #expect(error == nil, "\(text)")
                for (index, id) in ids.enumerated() {
                    let expected = !itemIDs.contains(id) ? before[index]
                        : isRemoving ? before[index].filter { $0 != path } : Set(before[index] + [path]).sorted()
                    #expect(after[index] == expected, "\(text)")
                }
                changedCount += 1
            } else {
                #expect(after == before && error != nil, "\(text)")
                refusedCount += 1
            }
        }
        #expect(changedCount >= 5 && refusedCount >= 5, "\(changedCount) changed, \(refusedCount) refused")
    }
}

/// The same numbers for the same seed (SplitMix64).
private struct Seeded: RandomNumberGenerator {
    var state: UInt64

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
#endif
