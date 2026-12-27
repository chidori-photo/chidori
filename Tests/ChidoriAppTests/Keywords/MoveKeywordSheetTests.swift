// Scenarios: features/labeling/move-keyword.feature
#if DEBUG
import AppKit
import SwiftUI
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

private let photos = ["beach.jpg", "sunset.jpg", "harbor.jpg", "missing.jpg"]

/// Family, and Rome in Italy, which beach.jpg has. No photo is selected.
@MainActor
private func makeModel(adding typed: String = "") async throws -> (AppModel, KeywordCatalogProbe) {
    let (model, probe) = try makeKeywordModel()
    if !typed.isEmpty { try model.createKeywords(typed) }
    model.expandsKeywordList = true
    model.selectItem(nil)
    await model.readKeywordTree()
    model.keywordList.setOpen(true, try model.keywordID("Italy"))
    return (model, probe)
}

@MainActor
private extension AppModel {
    var allPaths: [String] {
        get throws {
            let tree = try #require(environment).photoKeywords.all()
            return tree.keywords.map { tree.path(of: $0.id).map(\.name.text).joined(separator: " > ") }.sorted()
        }
    }

    var targets: [String] { keywordList.moving?.targets.map(\.path) ?? [] }

    /// Opens the sheet for a keyword.
    func startMoving(_ path: String) throws {
        startMovingKeyword(try keywordID(path))
        try #require(keywordList.moving != nil)
    }

    /// Goes to a place in the sheet, whatever is typed there.
    func goToTarget(_ path: String) throws {
        let target = try #require(keywordList.moving?.targets.first { $0.path == path }, "\(path) in \(targets)")
        keywordList.moving?.highlighted = target
    }

    /// Moves a keyword as dragging would.
    func move(_ path: String, into parent: String?) async throws {
        moveKeyword(try keywordID(path), into: try parent.map(keywordID))
        await newestChange?.value
    }

    /// Changes the catalog as part of a change that is still running until the gate opens.
    func changeLater(_ gate: AppTestGate, _ body: @escaping @Sendable (PhotoKeywords) throws -> Void) throws {
        let keywords = try #require(environment).photoKeywords
        afterEarlierChanges { model in
            await gate.wait()
            #expect(throws: Never.self) { try body(keywords) }
            model.keywordRevision += 1
            await model.readKeywordTree()
        }
    }
}

// MARK: - Choosing the place

@MainActor
@Test func typingFindsThePlaceAmongThousandsOfKeywords() async throws {
    let (model, probe) = try await makeModel(adding: (1...10_000).map { "Place \($0) > Café \($0)" }.joined(separator: ","))
    try model.startMoving("Italy > Rome")
    let reads = probe.treeReads.count
    #expect(model.targets == ["Top Level"])
    #expect(model.keywordList.moving?.highlighted == nil)

    model.typeKeywordTarget("cafe 77")
    #expect(model.targets.count == 9)
    #expect(model.targets.prefix(3) == ["Top Level", "Place 77 > Café 77", "Place 770 > Café 770"])
    #expect(model.keywordList.moving?.highlighted?.path == "Place 77 > Café 77")
    #expect(model.keywordList.moving?.hiddenCount == 103)
    #expect(model.spokenText?.text == "Place 77 > Café 77, 2 of 9")
    model.moveInKeywordTargets(forward: true)
    #expect(model.keywordList.moving?.highlighted?.path == "Place 770 > Café 770")
    #expect(model.spokenText?.text == "Place 770 > Café 770, 3 of 9")

    model.typeKeywordTarget("place 4711 > c")
    #expect(model.targets == ["Top Level", "Place 4711 > Café 4711"])
    #expect(model.keywordList.moving?.hiddenCount == 0)
    model.typeKeywordTarget("xyz")
    #expect(model.targets == ["Top Level"] && model.keywordList.moving?.highlighted == nil)
    #expect(model.spokenText?.text == "No keyword has this in its name.")
    #expect(probe.treeReads.count == reads)
}

/// Return must not take what the user didn't choose.
@MainActor
@Test func returnWithoutAPlaceDoesNothing() async throws {
    let (model, _) = try await makeModel()
    let before = try model.allPaths
    try model.startMoving("Italy > Rome")
    model.takeKeywordTarget()
    await model.newestChange?.value
    #expect(model.keywordList.moving != nil)
    #expect(model.spokenText?.text == "Choose where the keyword goes first.")
    #expect(try model.allPaths == before)
}

@MainActor
@Test func theTopLevelIsOfferedOnlyToKeywordsInOthers() async throws {
    let (model, _) = try await makeModel()
    try model.startMoving("Italy > Rome")
    model.typeKeywordTarget("fam")
    #expect(model.targets == ["Top Level", "Family"])
    model.moveInKeywordTargets(forward: false)
    #expect(model.keywordList.moving?.highlighted?.path == "Top Level")
    model.takeKeywordTarget()
    await model.newestChange?.value
    #expect(try model.allPaths == ["Family", "Italy", "Rome"])

    try model.startMoving("Rome")
    #expect(model.targets.isEmpty)
    model.typeKeywordTarget("fam")
    #expect(model.targets == ["Family"])
}

@MainActor
@Test(arguments: [
    ("Italy > Rome", "rome", "Italy > Rome", "A keyword can't go into itself or a keyword inside it."),
    ("Italy > Rome", "forum", "Italy > Rome > Forum", "A keyword can't go into itself or a keyword inside it."),
    ("Italy > Rome", "trav", "Travel", "Another keyword in “Travel” has this name. Rename one of them first."),
    ("Italy > Rome", "", "Top Level", "Another keyword at the top level has this name. Rename one of them first."),
    ("Italy > Rome", "ita", "Italy", "It is there already."),
])
func aPlaceThatAKeywordCannotGetSaysWhy(path: String, typed: String, target: String, reason: String) async throws {
    let (model, _) = try await makeModel(adding: "Italy > Rome > Forum, Travel > ROME")
    // A name alone would mean the one in Italy.
    try model.createKeywords("rome")
    await model.readKeywordTree()
    let (before, undo) = (try model.allPaths, model.undoState)
    try model.startMoving(path)
    model.typeKeywordTarget(typed)
    // Not the next one that it could go into, which Return would take.
    if !typed.isEmpty { #expect(model.keywordList.moving?.highlighted?.path == target) }
    try model.goToTarget(target)
    #expect(model.keywordList.moving?.problem == reason)
    #expect(model.keywordList.moving?.spoken?.hasSuffix(". \(reason)") == true)
    model.takeKeywordTarget()
    await model.newestChange?.value
    #expect(model.keywordList.moving != nil, "it stays open")
    #expect(model.spokenText?.text == reason)
    #expect(try model.allPaths == before)
    #expect(model.undoState == undo)
    #expect(model.keywordError == nil)
}

/// Another change can finish while I choose.
@MainActor
@Test func thePlacesFollowTheKeywords() async throws {
    let (model, _) = try await makeModel()
    let family = try model.keywordID("Family")
    try model.startMoving("Italy > Rome")
    model.typeKeywordTarget("fam")
    #expect(model.keywordList.moving?.problem == nil)
    try model.createKeywords("Family > Rome")
    await model.readKeywordTree()
    #expect(model.keywordList.moving?.highlighted?.parentID == family)
    #expect(model.keywordList.moving?.problem?.contains("in “Family”") == true)
}

// MARK: - Moving

@MainActor
@Test func theCatalogRefusesAPlaceThatWasTakenMeanwhile() async throws {
    let (model, _) = try await makeModel()
    let (gate, family) = (AppTestGate(), try model.keywordID("Family"))
    defer { gate.open() }
    let photo = try #require(model.folderContents?.items.first { $0.displayName == "missing.jpg" })
    let name = try KeywordName("rome")
    try model.changeLater(gate) { _ = try $0.add([.new(KeywordPath(name), inside: family)], to: [photo]) }
    try model.startMoving("Italy > Rome")
    model.typeKeywordTarget("fam")
    model.takeKeywordTarget()
    #expect(model.keywordList.moving == nil)
    gate.open()
    await model.newestChange?.value
    #expect(try model.allPaths == ["Family", "Family > rome", "Italy", "Italy > Rome"])
    #expect(model.keywordError?.userMessage
        == "“Italy > Rome” wasn't moved. Another keyword in “Family” has this name. Rename one of them first.")
    #expect(model.undoMenu.undo == nil)
}

@MainActor
@Test func aKeywordOrPlaceThatIsGoneMovesNothing() async throws {
    let (model, _) = try await makeModel()
    let (rome, family) = (try model.keywordID("Italy > Rome"), try model.keywordID("Family"))
    _ = try #require(model.environment).photoKeywords.delete(family)
    model.moveKeyword(rome, into: family)
    await model.newestChange?.value
    #expect(model.keywordError == .keywordNotFound)
    #expect(try model.allPaths == ["Italy", "Italy > Rome"])
}

@MainActor
@Test func aMoveCanBeUndoneInTheWindow() async throws {
    let (model, _) = try await makeModel()
    let keywords = try model.savedKeywords(of: ["beach.jpg"])
    try await model.move("Italy > Rome", into: "Family")
    #expect(try model.allPaths == ["Family", "Family > Rome", "Italy"])
    #expect(model.undoMenu.undo == "Move Keyword")
    await model.takeBack(.undo).value
    #expect(model.undoReport?.text == "Undid “Move Keyword”.")
    #expect(try model.allPaths == ["Family", "Italy", "Italy > Rome"])
    #expect(try model.savedKeywords(of: ["beach.jpg"]) == keywords)
    #expect(model.undoMenu.redo == "Move Keyword")
    await model.takeBack(.redo).value
    #expect(try model.allPaths == ["Family", "Family > Rome", "Italy"])

    try await model.move("Family > Rome", into: "Family")
    #expect(model.undoReport?.text == "Nothing changed, because “Rome” is there already.")
    #expect(model.undoMenu.undo == "Move Keyword")
}

@MainActor
@Test func whatUsesAKeywordStaysAboutTheSameOne() async throws {
    let (model, _) = try await makeModel(adding: "Travel")
    let (rome, travel) = (try model.keywordID("Italy > Rome"), try model.keywordID("Travel"))
    try model.select(["harbor.jpg"])
    model.changeSelectedKeyword(.add([.existing(rome)]))
    await model.newestChange?.value
    // Their order waits for another selection.
    model.heldRecentKeywords = nil
    model.chooseKeyword(.existing(rome))
    let before = try model.savedKeywords(of: photos)

    try await model.move("Italy", into: "Travel")
    #expect(model.chosenKeyword?.path == "Travel > Italy > Rome")
    #expect(model.chosenKeyword?.choice == .existing(rome))
    #expect(model.recentKeywords.first?.path == "Travel > Italy > Rome")
    #expect(try model.savedKeywords(of: photos) == before.map { $0.map {
        $0.hasPrefix("Italy") ? "Travel > \($0)" : $0
    }.sorted() })
    await model.readKeywords(of: model.itemsForKeywords)
    #expect(model.keywordList.marks?.mark(of: travel) == .onlyInside)
    #expect(model.keywordList.marks?.mark(of: rome) == .onAll)
}

/// A new one is known only by its path until then.
@MainActor
@Test func shiftKStaysAboutAKeywordThatWasChosenAsANewOne() async throws {
    let (model, _) = try await makeModel()
    model.chooseKeyword(.new(KeywordPath(try KeywordName("Travel"), [try KeywordName("Oslo")]), inside: nil))
    try model.createKeywords("Travel > Oslo")
    await model.readKeywordTree()
    let oslo = try model.keywordID("Travel > Oslo")
    #expect(model.chosenKeyword?.choice == .existing(oslo))
    try await model.move("Travel > Oslo", into: "Family")
    #expect(model.chosenKeyword?.choice == .existing(oslo))
    #expect(model.chosenKeyword?.path == "Family > Oslo")
}

@MainActor
@Test func theFilterFollowsAMove() async throws {
    let (model, _) = try await makeModel(adding: "Travel")
    await model.filter(keywords: [try model.keywordID("Travel")])
    #expect(model.folderContents?.items.map(\.displayName) == ["missing.jpg"])
    try await model.move("Italy", into: "Travel")
    #expect(model.folderContents?.items.map(\.displayName) == ["missing.jpg"], "nothing moves by itself")
    await model.updateFilteredPhotos(after: .keywords)
    let names = try #require(model.folderContents).items.map(\.displayName)
    #expect(names.contains("beach.jpg") && names.contains("missing.jpg"))
    #expect(FilterText.summary(model.namedFilter, in: model.filtering.keywords, labels: .colors) == "Travel")
}

@MainActor
@Test func theNumbersFollowAMove() async throws {
    let library = try await CountedLibrary()
    defer { library.remove() }
    let model = library.model
    try await library.startWithKeywordList()
    try model.select(["a.jpg", "b.jpg"])
    await model.addKeywords("Italy > Rome")
    try model.select(["a.jpg"])
    await model.addKeywords("Travel")
    await library.finishCounting()
    #expect(try library.keywordNumbers() == ["Italy": 2, "Italy > Rome": 2, "Travel": 1])
    try await model.move("Italy > Rome", into: "Travel")
    await library.finishCounting()
    #expect(try library.keywordNumbers() == ["Italy": 0, "Travel": 2, "Travel > Rome": 2])
}

// MARK: - One question at a time

@MainActor
@Test func whileAMoveIsAskedAboutNothingElseIs() async throws {
    let (model, _) = try await makeModel()
    let (rome, family) = (try model.keywordID("Italy > Rome"), try model.keywordID("Family"))
    model.filtering.isChoosingKeywords = true
    try model.startMoving("Italy > Rome")
    #expect(!model.filtering.isChoosingKeywords, "the popover would be in front of the sheet")
    #expect(model.keywordList.isAsking, "Return in the list is meant for the sheet")
    model.startMovingKeyword(family)
    #expect(model.keywordList.moving?.keywordID == rome)
    #expect(model.keywordError == .questionWasOpen(["Family"]))
    model.keywordError = nil
    model.askToDeleteKeyword(family)
    await model.newestChange?.value
    #expect(model.keywordList.deletion == nil)
    #expect(model.keywordError == .questionWasOpen(["Family"]))

    model.keywordList.moving = nil
    model.askToDeleteKeyword(family)
    await model.newestChange?.value
    model.startMovingKeyword(rome)
    #expect(model.keywordList.moving == nil && model.keywordList.deletion != nil)
}

@MainActor
@Test func aQuestionAboutManyPhotosDoesNotJoinTheOneAboutMoving() async throws {
    let folder = try await LargeFolder(names: ["a.jpg", "b.jpg", "c.jpg"])
    defer { folder.remove() }
    let model = folder.model
    model.selectItem(try #require(model.folderContents?.snapshot.itemIDs.first))
    await model.addKeywords("Boats")
    await model.readKeywordTree()
    let boats = try model.keywordID("Boats")
    model.selectAllItems(activating: nil)
    try model.startMoving("Boats")
    model.changeSelectedKeyword(.remove(boats))
    await model.newestChange?.value
    #expect(model.keywordsToConfirm == nil && model.keywordList.moving != nil)
    #expect(model.keywordError == .notRemoved(["Boats"], .questionWasOpen(["Boats"])))
}

// MARK: - In the window

@MainActor
private extension HostedApp {
    /// The sheet, once its field has the keyboard.
    func moveSheet() async throws -> NSWindow {
        try #require(model.keywordList.moving != nil)
        window.openForSheets()
        await waitUntil { (self.window.attachedSheet?.firstResponder as? NSText) != nil }
        await settle()
        let sheet = try #require(window.attachedSheet)
        try #require(sheet.alphaValue == 0, "nobody sees it")
        return sheet
    }

    func press(_ key: Key, in sheet: NSWindow) async throws {
        try #require(sheet.firstResponder).keyDown(with: try keyEvent(key))
        await settle()
    }

    func type(_ text: String, in sheet: NSWindow) throws {
        for letter in text { try pressAnywhere(String(letter), in: sheet) }
    }

    func waitUntilMoved() async {
        await waitUntil { self.window.attachedSheet == nil }
        await model.newestChange?.value
        await settle()
    }

    /// Whether the whole row of a keyword is in view.
    func showsRow(of path: String) throws -> Bool {
        let list = try panelList()
        let box = try panelElements().filter { $0.value(forKey: "accessibilityLabel") as? String == path }
            .compactMap { $0.value(forKey: "accessibilityFrame") as? NSRect }.map(window.convertFromScreen)
        return box.contains { list.convert(list.visibleRect, to: nil).contains($0) }
    }

    /// The names of the elements in the sheet with this role, and whether each is on.
    func elements(_ role: String, in sheet: NSWindow) -> [String: Bool] {
        var found: [String: Bool] = [:]
        func collect(_ element: NSObject) {
            guard element.responds(to: Selector(("accessibilityRole"))) else { return }
            if element.value(forKey: "accessibilityRole") as? String == role {
                let names = ["accessibilityLabel", "accessibilityTitle", "accessibilityValue"].compactMap {
                    element.value(forKey: $0) as? String
                }
                found[names.first { !$0.isEmpty } ?? ""] = element.value(forKey: "accessibilityEnabled") as? Bool
            }
            (element.value(forKey: "accessibilityChildren") as? [NSObject] ?? []).forEach(collect)
        }
        sheet.contentView.map(collect)
        return found
    }
}

extension WindowTests {
    @Test func iMoveAKeywordWithTheKeysAlone() async throws {
        let (model, _) = try await makeModel()
        let app = await HostedApp(model, size: NSSize(width: 1_200, height: 800))
        defer { app.close() }
        let (rome, keywords) = (try model.keywordID("Italy > Rome"), try model.savedKeywords(of: photos))
        model.goToKeywordList()
        await waitUntil { app.isInKeywordList }
        for _ in 1...3 { try await app.press(.down) }
        try #require(model.keywordList.highlighted == rome)
        try app.chooseInKeywordMenu("Move “Rome”…")
        let sheet = try await app.moveSheet()
        #expect(app.elements("AXButton", in: sheet)["Move"] == false)
        try app.type("fam", in: sheet)
        await app.settle()
        #expect(app.elements("AXButton", in: sheet)["Move"] == true)
        try app.type("\r", in: sheet)
        await app.waitUntilMoved()
        #expect(try model.allPaths == ["Family", "Family > Rome", "Italy"])
        #expect(try model.savedKeywords(of: photos) == keywords.map { $0.map {
            $0 == "Italy > Rome" ? "Family > Rome" : $0
        }.sorted() })
        #expect(app.isInKeywordList && model.keywordList.highlighted == rome)
        #expect(try app.showsRow(of: "Family > Rome"))
        #expect(model.spokenText?.text.hasPrefix("Moved “Rome” into “Family”. Family > Rome, ") == true)
        #expect(model.selection.isEmpty)
        try await app.press(.down)
        #expect(model.keywordList.highlightedRow?.path == "Italy")
    }

    /// The same with the button, and with the arrow keys.
    @Test func theSheetHasNamesForVoiceOver() async throws {
        let (model, _) = try await makeModel()
        let app = await HostedApp(model, size: NSSize(width: 1_200, height: 800))
        defer { app.close() }
        try model.startMoving("Italy > Rome")
        let sheet = try await app.moveSheet()
        let content = try #require(sheet.contentView)
        let texts = ExposedElement(content).all.map(\.text)
        #expect(texts.contains("Move “Rome”"))
        #expect(texts.contains("It is in “Italy” now. Photos keep it, and the keywords inside it go with it."))
        try app.type("a", in: sheet)
        await app.settle()
        #expect(app.views(NSTextField.self, in: content).contains {
            $0.accessibilityLabel() == "Find the Keyword to Move It Into" && $0.stringValue == "a"
        })
        #expect(app.elements("AXButton", in: sheet)
            == ["Top Level": true, "Family": true, "Italy": true, "Cancel": true, "Move": true])
        try await app.press(.down, in: sheet)
        #expect(model.keywordList.moving?.highlighted?.path == "Italy")
        #expect(app.elements("AXButton", in: sheet)["Move"] == false)
        #expect(ExposedElement(content).all.map(\.text).contains("It is there already."))
        #expect(model.spokenText?.text == "Italy, 3 of 3. It is there already.")
        try app.type("\r", in: sheet)
        await app.settle()
        #expect(app.window.attachedSheet === sheet)
    }

    @Test(arguments: [true, false])
    func escapeChangesNothing(isInList: Bool) async throws {
        let (model, _) = try await makeModel()
        let app = await HostedApp(model, size: NSSize(width: 1_200, height: 800))
        defer { app.close() }
        let (rome, before) = (try model.keywordID("Italy > Rome"), try model.allPaths)
        if isInList {
            model.goToKeywordList()
            await waitUntil { app.isInKeywordList }
            for _ in 1...3 { try await app.press(.down) }
        } else {
            app.window.makeFirstResponder(try app.grid())
        }
        try model.startMoving("Italy > Rome")
        let sheet = try await app.moveSheet()
        try app.type("fam", in: sheet)
        // Holding down the key that opened the sheet from the menu.
        try app.pressAnywhere("\r", in: sheet, isRepeat: true)
        await app.settle()
        #expect(app.window.attachedSheet === sheet)
        try await app.press(.escape, in: sheet)
        await app.waitUntilMoved()
        #expect(try model.allPaths == before)
        #expect(model.undoMenu.undo == nil)
        if isInList {
            #expect(app.isInKeywordList && model.keywordList.highlighted == rome)
        } else {
            #expect(app.window.firstResponder === (try app.grid()))
        }
    }

    enum Hidden: CaseIterable {
        case panel, section, parents
    }

    @Test(arguments: Hidden.allCases)
    func aMovedKeywordIsShownInTheList(hidden: Hidden) async throws {
        let names = (1...300).map { "K\(String(format: "%03d", $0))" }
        let (model, _) = try await makeModel(adding: (names + ["K290 > Inside"]).joined(separator: ", "))
        model.filtering.showsBar = true
        model.showsRightPanel = hidden != .panel
        model.expandsKeywordList = hidden != .section
        model.keywordList.setOpen(false, try model.keywordID("Italy"))
        let app = await HostedApp(model, size: NSSize(width: 1_300, height: 800))
        defer { app.close() }
        let rome = try model.keywordID("Italy > Rome")
        await model.filter(keywords: [rome])
        await app.settle()
        app.window.makeFirstResponder(try app.grid())
        try model.startMoving("Italy > Rome")
        let sheet = try await app.moveSheet()
        try app.type("k290 > i", in: sheet)
        try app.type("\r", in: sheet)
        await app.waitUntilMoved()
        await waitUntil { app.isInKeywordList }
        await app.settle()
        #expect(model.keywordList.highlighted == rome)
        #expect(try app.showsRow(of: "K290 > Inside > Rome"))
        #expect(model.spokenText?.text.hasPrefix("Moved “Rome” into “Inside”. K290 > Inside > Rome, ") == true)
        try await app.press(.down)
        #expect(model.keywordList.highlightedRow?.path == "K291")
    }

    @Test func theListKeepsItsPlace() async throws {
        let names = (1...300).map { "K\(String(format: "%03d", $0))" }
        let (model, _) = try await makeModel(adding: names.joined(separator: ", "))
        model.showsRightPanel = true
        let app = await HostedApp(model, size: NSSize(width: 1_200, height: 800))
        defer { app.close() }
        let list = try app.panelList()
        list.scrollRowToVisible(list.numberOfRows / 2)
        await app.settle()
        // In the middle of what is in view, so that neither row has to be scrolled to.
        let middle = list.row(at: NSPoint(x: 20, y: list.visibleRect.midY))
        let row = try #require(model.keywordList.rows.dropFirst(model.keywordList.rows.count - (list.numberOfRows - middle)).first)
        let next = try #require(model.keywordList.rows.drop { $0 != row }.dropFirst().first)
        let top = list.visibleRect.minY
        try #require(top > 1_000)
        model.moveKeyword(next.keywordID, into: row.keywordID)
        await model.newestChange?.value
        await app.settle()
        #expect(model.keywordList.highlightedRow?.path == "\(row.name) > \(next.name)")
        #expect(app.isInKeywordList)
        #expect(try app.showsRow(of: "\(row.name) > \(next.name)"))
        #expect(abs(list.visibleRect.minY - top) < 1, "from \(top) to \(list.visibleRect.minY)")
    }

    @Test func aMoveThatFinishesLateLeavesTheKeyboardWhereItIs() async throws {
        let (model, _) = try await makeModel()
        model.showsRightPanel = true
        let app = await HostedApp(model, size: NSSize(width: 1_200, height: 800))
        defer { app.close() }
        try await app.select("harbor.jpg")
        let gate = AppTestGate()
        defer { gate.open() }
        model.afterEarlierChanges { _ in await gate.wait() }
        try model.startMoving("Italy > Rome")
        let sheet = try await app.moveSheet()
        try app.type("fam\r", in: sheet)
        await waitUntil { app.window.attachedSheet == nil }
        await waitUntil { app.isInKeywordList }
        #expect(model.keywordList.highlightedRow?.path == "Italy > Rome", "it is still there")
        try app.pressAnywhere("k", .command)
        await waitUntil { app.isInKeywordField }
        for letter in "be" { try app.pressAnywhere(String(letter)) }
        gate.open()
        await model.newestChange?.value
        await app.settle()
        #expect(try model.allPaths.contains("Family > Rome"))
        #expect(app.isInKeywordField && app.keywordField?.stringValue == "be")
        #expect(model.keywordList.highlighted == nil)
        #expect(model.spokenText?.text == "Moved “Rome” into “Family”")
    }
}
#endif
