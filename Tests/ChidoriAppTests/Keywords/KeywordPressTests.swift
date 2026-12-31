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
private func openList(
    selecting names: [String], adding typed: String = "Boats", size: NSSize = NSSize(width: 1_200, height: 800)
) async throws -> HostedApp {
    let (model, _) = try makeKeywordModel()
    try model.createKeywords(typed)
    model.expandsKeywordList = true
    model.expandsKeywording = false
    model.expandsRecentKeywords = false
    model.showsRightPanel = true
    await model.readKeywordTree()
    model.keywordList.setOpen(true, try model.keywordID("Italy"))
    try model.select(names)
    let app = await HostedApp(model, size: size)
    await app.openForClicks()
    await app.showNewMarks()
    app.window.makeFirstResponder(try app.grid())
    return app
}

private extension HostedApp {
    /// Waits until the boxes are about the selected photos as they are now.
    func showNewMarks() async {
        await readNewMarks()
        await settle()
    }

    /// The same before the window shows them.
    func readNewMarks() async {
        await model.newestChange?.value
        await waitUntil {
            self.model.itemsForKeywords.isEmpty
                || self.model.keywordList.marks != nil && self.model.selectionKeywordsRevision == self.model.keywordRevision
        }
    }

    /// What draws the box.
    func checkbox(of path: String) throws -> NSButton {
        let frame = try keywordBox(path).frame
        return try #require(views(NSButton.self, in: try panelList()).first {
            window.convertToScreen($0.convert($0.bounds, to: nil)) == frame
        })
    }

    /// Down, or up for less than 0, and not beyond the ends.
    func scrollKeywords(byRows rows: Int) throws {
        let scrollView = try #require(panelList().enclosingScrollView)
        let clip = scrollView.contentView
        let place = clip.bounds.offsetBy(dx: 0, dy: CGFloat(rows) * OutlinePresentationMetrics.rowHeight)
        clip.scroll(to: clip.constrainBoundsRect(place).origin)
        scrollView.reflectScrolledClipView(clip)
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

/// What happens to the list while the mouse button is down on the box of Boats, its first row.
enum ListWhilePressing: CaseIterable {
    case rowAbove, rowBelow, narrowedWithoutIt, narrowedToIt, deleted, renamed, closed, scrolled, scrolledFar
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
        case .loupe:
            #expect([after[1], after[3]].allSatisfy { $0.contains("Italy > Rome") } && model.keywordError == nil)
            #expect([after[0], after[2]] == [before[0], before[2]])
        case .otherPhoto, .onePhotoMore:
            #expect(after == before)
            #expect(model.keywordError == .notAdded(["Rome"], .selectionChanged))
        case .sameKeyword:
            #expect(after == before)
            #expect(model.keywordError == .notAdded(["Rome"], .keywordsChanged))
        }
        // The box says what the photos have, and not what the click wanted.
        await app.showNewMarks()
        app.expectKeyboard(in: try app.largePhoto ?? app.grid())
        let isChecked = event != .onePhotoMore
        #expect(try app.keywordBox("Italy > Rome").state == (isChecked ? "checked" : "unchecked"))
        #expect(try app.checkbox(of: "Italy > Rome").state == (isChecked ? .on : .off), "and it looks like that")
    }

    /// The tree uses the views of rows again for others. The view that I pressed can have another keyword by
    /// the time I let go, and another row can be under the pointer.
    @Test(arguments: ListWhilePressing.allCases)
    func aPressNeverReachesAnotherKeyword(event: ListWhilePressing) async throws {
        // More than there is room for.
        let app = try await openList(
            selecting: ["harbor.jpg"], adding: (["Boats"] + (10...99).map { "K\($0)" }).joined(separator: ","))
        defer { app.close() }
        let model = app.model
        let boats = try model.keywordID("Boats")
        let (box, before) = (try app.point(.box, of: "Boats"), try model.savedKeywords(of: photos))
        try await app.mouse(.leftMouseDown, at: box)
        let keywords = try #require(model.keywordTree).keywords
        switch event {
        case .rowAbove:
            model.keywordTree = try KeywordTree(keywords + [Keyword(id: 9_999, parentID: nil, name: try KeywordName("Alps"))])
        case .rowBelow:
            model.keywordTree = try KeywordTree(keywords + [Keyword(id: 9_999, parentID: nil, name: try KeywordName("Cats"))])
        case .narrowedWithoutIt: model.keywordList.text = "fam"
        case .narrowedToIt: model.keywordList.text = "boa"
        case .deleted: model.keywordTree = try KeywordTree(keywords.filter { $0.id != boats })
        case .renamed:
            model.keywordTree = try KeywordTree(keywords.map {
                $0.id == boats ? Keyword(id: boats, parentID: nil, name: try KeywordName("Zoo")) : $0
            })
        case .closed: model.expandsKeywordList = false
        case .scrolled: try app.scrollKeywords(byRows: 3)
        // Boats has no view any more, or another keyword has it.
        case .scrolledFar: try app.scrollKeywords(byRows: 50)
        }
        await app.settle()
        try await app.mouse(.leftMouseUp, at: box)
        await model.newestChange?.value
        let after = try model.savedKeywords(of: photos)
        #expect(after == before || after == before.dropLast() + [["Boats"]], "\(after)")
        // The box is still where I pressed it.
        if event == .rowBelow { #expect(after != before) }
    }

    /// The list can do anything while the mouse button is down, or right before. What I pressed is what the row
    /// under the pointer showed then, whatever the app thinks was there.
    @Test(arguments: 1...4 as ClosedRange<UInt64>)
    func whateverTheListDoesDuringAPressNoOtherKeywordChanges(seed: UInt64) async throws {
        let typed = ["Boats"] + (10...69).map { $0.isMultiple(of: 5) ? "K\($0) > Inside \($0)" : "K\($0)" }
        let app = try await openList(
            selecting: ["harbor.jpg"], adding: typed.joined(separator: ","), size: HostedApp.smallest)
        defer { app.close() }
        let model = app.model
        var random = Seeded(state: seed)
        let itemIDs = try photos.map { name in try #require(model.folderContents?.items.first { $0.displayName == name }).id }
        let catalog = try #require(model.environment).photoKeywords
        func saved() throws -> [Set<Int64>] { try itemIDs.map { Set(try catalog.counts(ofSelection: [$0]).onAll.keys) } }
        let all = try catalog.all().keywords
        // No two keywords ever have the same name here.
        var idsByName = Dictionary(uniqueKeysWithValues: all.map { ($0.name.text, $0.id) })
        let inCatalog = Set(all.map(\.id))
        let list = try app.panelList()
        var madeCount = 0

        func changeList() throws {
            let tree = try #require(model.keywordTree)
            let one = try #require(tree.keywords.randomElement(using: &random))
            madeCount += 1
            let newName = "K\(Int.random(in: 10...69, using: &random)) new \(madeCount)"
            switch Int.random(in: 0...6, using: &random) {
            case 0:
                let new = Keyword(id: 100_000 + Int64(madeCount), parentID: nil, name: try KeywordName(newName))
                idsByName[newName] = new.id
                model.keywordTree = try KeywordTree(tree.keywords + [new])
            case 1:
                model.keywordTree = try KeywordTree(tree.keywords.filter { keyword in
                    !tree.path(of: keyword.id).contains { $0.id == one.id }
                })
            case 2:
                idsByName[newName] = one.id
                model.keywordTree = try KeywordTree(tree.keywords.map {
                    $0.id == one.id ? Keyword(id: one.id, parentID: one.parentID, name: try KeywordName(newName)) : $0
                })
            case 3: model.keywordList.text = ["", "", "1", "inside", "k3"].randomElement(using: &random) ?? ""
            case 4: model.keywordList.setOpen(.random(using: &random), one.id)
            case 5:
                // What a click on a triangle does.
                let item = list.item(atRow: .random(in: 0..<max(1, list.numberOfRows), using: &random))
                if list.isItemExpanded(item) { list.collapseItem(item) } else if item != nil { list.expandItem(item) }
            default: try app.scrollKeywords(byRows: .random(in: -30...30, using: &random))
            }
        }
        /// The boxes that a click would reach now, with what their rows show.
        func boxesInView() throws -> [(name: String, point: NSPoint)] {
            let rows = Range(list.rows(in: list.visibleRect)) ?? 0..<0
            return try rows.compactMap { row in
                guard let cell = list.view(atColumn: 0, row: row, makeIfNecessary: false) as? OutlineRowCellView,
                      let box = cell.checkbox else {
                    return nil
                }
                let point = box.convert(NSPoint(x: box.bounds.midX, y: box.bounds.midY), to: nil)
                return try app.viewUnderMouse(at: point)?.isDescendant(of: box) == true ? (cell.titleText, point) : nil
            }
        }

        var (changedCount, disturbedCount) = (0, 0)
        for round in 1...50 {
            await model.readKeywordTree()
            for _ in 0..<Int.random(in: 0...2, using: &random) { try changeList() }
            await app.readNewMarks()
            await waitUntilMainThreadIsIdle()
            app.window.layoutIfNeeded()
            // Sometimes the window doesn't show the last change yet.
            let isLate = Int.random(in: 0...3, using: &random) == 0
            if isLate { try changeList() }
            guard let (name, point) = try boxesInView().randomElement(using: &random) else {
                continue
            }
            let pressed = try #require(idsByName[name], "\(name)")
            let before = try saved()
            app.window.sendEvent(try app.keywordMouseEvent(.leftMouseDown, at: point))
            let count = Int.random(in: 0...3, using: &random)
            for _ in 0..<count {
                try changeList()
                // Now SwiftUI gives the list what is new.
                if Bool.random(using: &random) { await waitUntilMainThreadIsIdle() }
            }
            app.window.sendEvent(try app.keywordMouseEvent(.leftMouseUp, at: point))
            await model.newestChange?.value
            let after = try saved()
            let expected = Array(before.dropLast()) + [before[3].symmetricDifference([pressed])]
            #expect(after == before || after == expected, "round \(round): \(name)")
            if after != before { changedCount += 1 }
            if count > 0 || isLate {
                disturbedCount += 1
            } else if inCatalog.contains(pressed) {
                #expect(after == expected, "round \(round): nothing came in between for \(name)")
            }
        }
        #expect(changedCount >= 15 && disturbedCount >= 25, "\(changedCount) changed, \(disturbedCount) disturbed")
    }

    /// The triangle belongs to AppKit's list, which tells what it did.
    @Test func noKeyIsAboutAKeywordThatATriangleHid() async throws {
        let app = try await openList(selecting: ["harbor.jpg"])
        defer { app.close() }
        let model = app.model
        let before = try model.savedKeywords(of: photos)
        try await app.mouse(.leftMouseDown, at: app.point(.name, of: "Italy > Rome"))
        try await app.mouse(.leftMouseUp, at: app.point(.name, of: "Italy > Rome"))
        try #require(model.keywordList.highlightedRow?.path == "Italy > Rome")
        try app.pressTriangle(of: "Italy")
        await app.settle()
        #expect(model.keywordList.highlighted == nil)
        try await app.press(.returnKey)
        await model.newestChange?.value
        #expect(try model.savedKeywords(of: photos) == before)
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
