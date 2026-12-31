// Scenarios: features/collections/move-rules.feature
#if DEBUG
import AppKit
import SwiftUI
import Testing
import ChidoriDomain
@testable import ChidoriApp

private typealias Place = RuleDraft.Place

/// Rules as text, such as `red any(blue green)`, inside "all of these". A color is a label.
private func parsed(_ text: String) throws -> CollectionRule {
    var words = text.replacing("(", with: " ( ").replacing(")", with: " ) ").split(separator: " ").map(String.init)[...]
    func group() throws -> [CollectionRule] {
        var rules: [CollectionRule] = []
        while let word = words.popFirst(), word != ")" {
            if words.first == "(" {
                words.removeFirst()
                rules.append(word == "any" ? .any(try group()) : .all(try group()))
            } else {
                let label = ChidoriDomain.Label(rawValue: word)
                let requiredLabel: ChidoriDomain.Label = try #require(label)
                rules.append(.label(requiredLabel))
            }
        }
        return rules
    }
    return .all(try group())
}

private extension RuleDraft {
    init(_ text: String) throws { self.init(try RuleTree(parsed(text))) }

    /// The same text again.
    var text: String {
        func text(_ row: Row) -> String {
            switch row.content {
            case .rule(let rule):
                if case .label(let label?) = rule.value { label.rawValue } else { "?" }
            case .group(let kind, let rows):
                "\(kind == .any ? "any" : "all")(\(rows.map(text).joined(separator: " ")))"
            }
        }
        return String(text(root).dropFirst("all(".count).dropLast())
    }

    /// The row of a label, or the first group of this kind that isn't the outermost one.
    func id(_ name: String) throws -> Int {
        let label = ChidoriDomain.Label(rawValue: name)
        let line = lines().dropFirst().first { line in
            switch line.row.content {
            case .rule(let rule): rule.value == .label(label)
            case .group(let kind, _): name == "\(kind)"
            }
        }
        return try #require(line, "\(name)").id
    }
}

// MARK: - Where a rule can go

@Test(arguments: [
    ("red blue green", "green", .up, "red green blue"), ("red blue green", "red", .down, "blue red green"),
    ("red blue", "red", .up, nil), ("red blue", "blue", .down, nil),
    // A group with all that is in it, and past one.
    ("red any(blue green)", "any", .up, "any(blue green) red"), ("red any(blue green)", "red", .down, "any(blue green) red"),
    ("any(red blue)", "red", .up, nil), ("any(red blue)", "blue", .down, nil),
    ("any(red blue green) yellow", "red", .outOfGroup, "any(blue green) red yellow"),
    ("any(red blue)", "any", .outOfGroup, nil), ("red", "red", .outOfGroup, nil),
    ("any(red blue) green yellow", "green", .intoGroupAbove, "any(red blue green) yellow"),
    ("any(red) all(blue)", "all", .intoGroupAbove, "any(red all(blue))"),
    ("red blue any(green)", "blue", .intoGroupAbove, nil), ("any(green) red blue", "blue", .intoGroupAbove, nil),
    ("any(red) blue", "any", .intoGroupAbove, nil),
    // The only rule of a group takes it along, and also the one around that.
    ("red any(blue) green", "blue", .outOfGroup, "red blue green"),
    ("any(red blue) all(green)", "green", .outOfGroup, "any(red blue) green"),
    ("any(all(red)) blue", "red", .outOfGroup, "any(red) blue"),
] as [(String, String, RuleDraft.MoveStep, String?)])
func aStepMovesARule(before: String, name: String, step: RuleDraft.MoveStep, after: String?) throws {
    let draft = try RuleDraft(before)
    let id = try draft.id(name)
    guard let after else {
        #expect(draft.place(step, from: id) == nil)
        return
    }
    let place = try #require(draft.place(step, from: id))
    guard case .moved(let new) = draft.moving(id, to: place) else {
        Issue.record("It stayed")
        return
    }
    #expect(new.text == after)
    #expect(new[id] == draft[id] && draft.canMove(id, to: place))
}

@Test func theOnlyRuleOfGroupsTakesThemAlong() throws {
    let draft = try RuleDraft("any(all(red)) blue")
    let red = try draft.id("red")
    #expect(draft.moving(red, to: Place(groupID: 0, index: 2)) == .moved(try RuleDraft("blue red")))
}

@Test func aGroupNeverGoesIntoItself() throws {
    let draft = try RuleDraft("red any(blue all(green))")
    let (any, all) = (try draft.id("any"), try draft.id("all"))
    for place in [Place(groupID: any, index: 0), Place(groupID: any, index: 2), Place(groupID: all, index: 1)] {
        #expect(draft.moving(any, to: place) == .nowhere)
    }
    // Nor does the outermost one, or something that is gone, and nothing goes where nothing is.
    #expect(draft.moving(0, to: Place(groupID: any, index: 0)) == .nowhere)
    #expect(draft.moving(99, to: Place(groupID: 0, index: 0)) == .nowhere)
    for place in [Place(groupID: 0, index: 3), Place(groupID: 0, index: -1), Place(groupID: try draft.id("red"), index: 0)] {
        #expect(draft.moving(all, to: place) == .nowhere, "\(place)")
    }
    // Right before and right behind itself is where it is.
    for index in [1, 2] { #expect(draft.moving(any, to: Place(groupID: 0, index: index)) == .nowhere) }
}

/// The deepest rule is in level 10, and the outermost group is the first one.
@Test func aMoveKeepsToTheLimitOfLevels() throws {
    let deepest = String(repeating: "all(", count: 8) + "red" + String(repeating: ")", count: 8)
    let draft = try RuleDraft(deepest + " any(blue) green")
    let inner = try #require(draft.lines().last { if case .group(.all, _) = $0.row.content { true } else { false } }).id
    #expect(draft.canMove(try draft.id("green"), to: Place(groupID: inner, index: 1)))
    #expect(draft.moving(try draft.id("any"), to: Place(groupID: inner, index: 1)) == .tooDeep)
    // The deep one is as deep as it can be already.
    let all = try draft.id("all")
    #expect(draft.moving(all, to: Place(groupID: try draft.id("any"), index: 0)) == .tooDeep)
    #expect(draft.canMove(all, to: Place(groupID: 0, index: 3)))
}

@Test func randomMovesLoseNothing() throws {
    var random = SplitMix64(seed: 300)
    var draft = try RuleDraft("red any(blue all(green yellow) purple) any(red) all(any(blue) green)")
    func leaves(_ draft: RuleDraft) -> [Int] {
        draft.lines().filter { if case .rule = $0.row.content { true } else { false } }.map(\.id)
    }
    let rules = Set(leaves(draft))
    var movedCount = 0
    for _ in 1...2_000 {
        let lines = draft.lines()
        let id = try #require(lines.randomElement(using: &random)).id
        let group = try #require(lines.randomElement(using: &random)).id
        let place = Place(groupID: group, index: Int.random(in: 0...3, using: &random))
        guard case .moved(let new) = draft.moving(id, to: place) else { continue }
        movedCount += 1
        #expect(leaves(new).count == rules.count && Set(leaves(new)) == rules)
        #expect(new[id] == draft[id], "with everything in it")
        #expect(new.lines().first { $0.id == id }?.parent?.id == group)
        #expect(new.lines().allSatisfy { if case .group(_, let rows) = $0.row.content { !rows.isEmpty } else { true } })
        #expect(new.lines().allSatisfy { $0.depth < RuleTree.maxDepth })
        // The others in that group keep their order.
        func others(_ draft: RuleDraft) -> [Int] { draft.lines().filter { $0.parent?.id == group && $0.id != id }.map(\.id) }
        let left = Set(new.lines().map(\.id))
        #expect(others(new) == others(draft).filter(left.contains))
        draft = new
    }
    #expect(movedCount > 200)
}

// MARK: - In the sheet

@MainActor
private func makeEditor(_ text: String) throws -> (model: AppModel, editor: CollectionEditor) {
    let model = PreviewFixtures.makeCollectionsModel()
    let editor = try PreviewFixtures.makeEditor(of: parsed(text))
    model.collections.editor = editor
    return (model, editor)
}

@MainActor
@Test func theMovedRuleStaysChosen() throws {
    let (_, editor) = try makeEditor("any(red blue) green")
    let (green, any) = (try editor.draft.id("green"), try editor.draft.id("any"))
    editor.setClosed(true, any)
    editor.selectedRow = green
    editor.move(.intoGroupAbove, green)
    #expect(editor.draft.text == "any(red blue green)")
    #expect(editor.selectedRow == green && editor.selectedLine != nil, "its group opens")
    #expect(editor.hasChanges && editor.moveCount == 1)
    editor.move(.outOfGroup, green)
    #expect(!editor.hasChanges, "everything is as before")
    // One that wasn't chosen, as with its handle.
    let red = try editor.draft.id("red")
    editor.move(red, to: Place(groupID: 0, index: 0))
    #expect(editor.draft.text == "red any(blue) green" && editor.selectedRow == red)
    editor.move(.up, red)
    #expect(editor.moveCount == 3, "it is the first one")
}

@MainActor
@Test func iReadWhyAGroupCantGoDeeper() throws {
    let deepest = String(repeating: "all(", count: 8) + "red" + String(repeating: ")", count: 8)
    let (_, editor) = try makeEditor("any(green) \(deepest)")
    let all = try editor.draft.id("all")
    let before = editor.draft
    editor.move(.intoGroupAbove, all)
    #expect(editor.draft == before && editor.moveCount == 0)
    #expect(editor.failure == "It can't go there, because groups can only be in 10 levels.")
    #expect(editor.actions(for: all).map(\.isPossible) == [true, false, false, false, true])
    editor.move(.up, all)
    #expect(editor.failure == nil && editor.moveCount == 1)
}

@MainActor
@Test func nothingMovesWhileASaveWaits() throws {
    let (_, editor) = try makeEditor("red blue green")
    let blue = try editor.draft.id("blue")
    editor.drag.frames = Dictionary(uniqueKeysWithValues: editor.lines.enumerated().map {
        ($1.id, CGRect(x: 0, y: 32 * $0, width: 600, height: 30))
    })
    editor.drag.begin(blue)
    editor.drag.move(from: .zero, to: CGPoint(x: 0, y: 500), level: 20, in: editor.draft, closed: [])
    try #require(editor.drag.target?.place == Place(groupID: 0, index: 3))
    let action = try #require(editor.actions(for: blue).first)
    let number = editor.beginSaving(hasToWait: true)
    #expect(editor.drag.row == nil && editor.drag.end() == nil)
    #expect(editor.actions(for: blue).isEmpty)
    editor.move(.up, blue)
    editor.move(blue, to: Place(groupID: 0, index: 0))
    action.run()
    #expect(editor.beginWriting(number))
    editor.move(.down, blue)
    #expect(editor.draft.text == "red blue green" && editor.moveCount == 0)
    editor.savingFailed()
    action.run()
    #expect(editor.draft.text == "blue red green")
}

// MARK: - Dragging

/// Rows of 30 points with 2 between them.
@MainActor
@Test(arguments: [
    // Between the line of a group and its first rule is only one place.
    ("red", 95, 0, "any 0 line 3 2"), ("red", 95, -3, "any 0 line 3 2"),
    // Behind the last rule of a group: into it or behind it.
    ("red", 159, 0, "0 2 line 5 1"), ("red", 159, 1, "any 2 line 5 2"), ("red", 159, 7, "any 2 line 5 2"),
    ("red", 1_000, 0, "0 3 line 6 1"), ("yellow", -50, 0, "0 0 line 1 1"),
    ("green", 159, -1, "0 2 line 5 1"),
    // Where they are, and a group into itself.
    ("red", 40, 0, nil), ("red", 65, 0, nil), ("green", 159, 0, nil), ("any", 127, 0, nil), ("any", 127, -1, nil),
    ("any", 159, 0, nil), ("any", 159, 1, nil),
    // On the line of an open group is no place of its own.
    ("yellow", 78, 0, "0 1 line 2 1"),
] as [(String, CGFloat, Int, String?)])
func aDragGoesBetweenTwoRows(name: String, y: CGFloat, levels: Int, target: String?) throws {
    let draft = try RuleDraft("red any(blue green) yellow")
    let any = try draft.id("any")
    let lines = draft.lines()
    let frames = Dictionary(uniqueKeysWithValues: lines.enumerated().map {
        ($1.id, CGRect(x: 0, y: 32 * $0, width: 600, height: 30))
    })
    let found = RuleDrag.target(of: try draft.id(name), at: y, levels: levels, in: draft, lines: lines, frames: frames)
    #expect(found.map { found in
        guard case .line(let above, let depth) = found.mark else { return "\(found.mark)" }
        let index = lines.firstIndex { $0.id == above }.map { $0 + 1 } ?? -1
        return "\(found.place.groupID == any ? "any" : "\(found.place.groupID)") \(found.place.index) line \(index) \(depth)"
    } == target)
}

@MainActor
@Test func theMiddleOfAClosedGroupIsItsEnd() throws {
    let draft = try RuleDraft("red any(blue green) yellow")
    let (any, yellow) = (try draft.id("any"), try draft.id("yellow"))
    let lines = draft.lines(closed: [any])
    let frames = Dictionary(uniqueKeysWithValues: lines.enumerated().map {
        ($1.id, CGRect(x: 0, y: 32 * $0, width: 600, height: 30))
    })
    func target(_ id: Int, _ y: CGFloat) -> RuleDrag.Target? {
        RuleDrag.target(of: id, at: y, levels: 0, in: draft, lines: lines, frames: frames)
    }
    #expect(target(yellow, 80) == RuleDrag.Target(place: Place(groupID: any, index: 2), mark: .group(any)))
    #expect(try target(yellow, 67) == RuleDrag.Target(place: Place(groupID: 0, index: 1), mark: .line(below: try draft.id("red"), depth: 1)))
    #expect(target(any, 80) == nil)
}

/// The sheet in a window that is never shown.
@MainActor
private final class MoveWindow {
    let model: AppModel
    let editor: CollectionEditor
    private let window: PretendWindow

    init(_ text: String, height: CGFloat = 500) throws {
        (model, editor) = try makeEditor(text)
        window = PretendWindow(
            contentRect: NSRect(x: 0, y: 0, width: 760, height: height), styleMask: .borderless, backing: .buffered,
            defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: CollectionEditorView(model: model, editor: editor))
    }

    var focused: NSResponder? {
        get { window.firstResponder }
        set { window.makeFirstResponder(newValue) }
    }

    func settle() async {
        for _ in 1...2 {
            await waitUntilMainThreadIsIdle()
            window.layoutIfNeeded()
        }
        await waitUntilMainThreadIsIdle()
    }

    private func views<View: NSView>(_ type: View.Type) async throws -> [View] {
        await settle()
        func all(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(all) }
        return all(try #require(window.contentView)).compactMap { $0 as? View }
    }

    func list() async throws -> RuleListView { try #require(try await views(RuleListView.self).first) }

    func handle(_ name: String) async throws -> RuleHandleView {
        let label = try editor.draft.id(name)
        return try #require(try await views(RuleHandleView.self).first { $0.handle?.place.row == label })
    }

    func press(_ key: NSEvent.SpecialKey, _ modifiers: NSEvent.ModifierFlags = .option) async throws {
        try press(String(key.unicodeScalar), modifiers)
        await settle()
    }

    func press(_ characters: String, _ modifiers: NSEvent.ModifierFlags = []) throws {
        let event = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: 0, context: nil,
            characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: 0))
        try #require(window.firstResponder).keyDown(with: event)
    }

    /// A point of the window beside the row with this index, from its top.
    func point(row: Int, fromTop part: CGFloat, x: CGFloat = 0) throws -> NSPoint {
        let frame = try #require(editor.drag.frames[editor.lines[row].id])
        return try #require(editor.drag.area).convert(NSPoint(x: x, y: frame.minY + part * frame.height), to: nil)
    }

    func send(_ type: NSEvent.EventType, _ point: NSPoint, to handle: RuleHandleView) throws {
        let event = try #require(NSEvent.mouseEvent(
            with: type, location: point, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
            context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        switch type {
        case .leftMouseDown: handle.mouseDown(with: event)
        case .leftMouseDragged: handle.mouseDragged(with: event)
        default: handle.mouseUp(with: event)
        }
    }

    func center(of handle: NSView) -> NSPoint {
        handle.convert(NSPoint(x: handle.bounds.midX, y: handle.bounds.midY), to: nil)
    }

    /// macOS asks the buttons of the sheet for Escape before any view gets the key.
    func pressEscapeForTheSheet() throws -> Bool {
        let event = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
            context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53))
        return window.performKeyEquivalent(with: event)
    }

    func press(_ label: String, inRow row: Int) async throws {
        let buttons = try await views(NSButton.self).filter { $0.accessibilityLabel() == label }
        let button = try #require(buttons.first { button in
            let y = button.convert(NSPoint(x: 0, y: button.bounds.midY), to: editor.drag.area).y
            return editor.drag.frames[row].map { ($0.minY...$0.maxY).contains(y) } == true
        })
        button.sendAction(button.action, to: button.target)
        await settle()
    }

    /// The visible part of the list, in the window.
    func visibleList() throws -> NSRect {
        let clip = try #require(editor.drag.area?.enclosingScrollView?.contentView)
        return clip.convert(clip.bounds, to: nil)
    }

    func close() {
        window.contentView = nil
        window.close()
    }
}

extension WindowTests {
    @Test func optionAndTheArrowKeysMoveTheChosenRule() async throws {
        let sheet = try MoveWindow("any(red blue) green yellow")
        defer { sheet.close() }
        let editor = sheet.editor
        let list = try await sheet.list()
        sheet.focused = list
        editor.selectedRow = try editor.draft.id("yellow")
        await sheet.settle()
        let announcements = RecordedAnnouncements()
        defer { announcements.stop() }
        let steps: [(NSEvent.SpecialKey, String, String)] = [
            (.upArrow, "any(red blue) yellow green", "Moved. Rule 2 of 3 in All of"),
            (.rightArrow, "any(red blue yellow) green", "Moved. Rule 3 of 3 in Any of"),
            (.upArrow, "any(red yellow blue) green", "Moved. Rule 2 of 3 in Any of"),
            (.downArrow, "any(red blue yellow) green", "Moved. Rule 3 of 3 in Any of"),
            (.leftArrow, "any(red blue) yellow green", "Moved. Rule 2 of 3 in All of"),
        ]
        for (key, text, said) in steps {
            try await sheet.press(key)
            #expect(editor.draft.text == text)
            // Windows of other tests can say something at the same time.
            let heard = announcements.said().joined(separator: " ")
            #expect(heard.contains(said) && heard.ranges(of: "Moved.").count == 1 && !heard.contains("Label is"))
            #expect(try sheet.focused === list && editor.selectedRow == editor.draft.id("yellow"))
            #expect((list.accessibilityValue() as? String)?.hasPrefix("Color Label is Yellow. Rule") == true)
        }
        // With another key, they do what they did before or nothing.
        try await sheet.press(.upArrow, [.option, .command])
        #expect(editor.draft.text == steps.last?.1)
        try await sheet.press(.upArrow, [])
        #expect(try editor.draft.text == steps.last?.1 && editor.selectedRow == editor.draft.id("blue"))
    }

    @Test func theHandleHasEachMoveForTheKeyboardAndVoiceOver() async throws {
        let sheet = try MoveWindow("any(red) blue")
        defer { sheet.close() }
        let editor = sheet.editor
        let handle = try await sheet.handle("blue")
        #expect(handle.accessibilityLabel() == "Move, Color Label is Blue. Rule 2 of 2 in All of")
        let names = { (view: NSView) in view.accessibilityCustomActions()?.map(\.name) }
        #expect(names(handle) == ["Move Up", "Move into Group Above", "Remove Rule"])
        let menu = handle.makeMenu()
        #expect(menu.items.map(\.title) == [
            "Move Up", "Move Down", "Move Out of Group", "Move into Group Above", "Remove Rule",
        ])
        #expect(menu.items.map(\.isEnabled) == [true, false, false, true, true])
        #expect(menu.items[3].keyEquivalentModifierMask == .option)

        // Return goes to the first menu as before, and from there back to the handle.
        let list = try await sheet.list()
        sheet.focused = list
        editor.selectedRow = try editor.draft.id("blue")
        try await sheet.press(.carriageReturn, [])
        #expect((sheet.focused as? NSView)?.accessibilityLabel() == "What the rule is about")
        try sheet.press("\u{19}", .shift)
        #expect(sheet.focused === handle)
        // The keys that move work there too, and then go on in the list.
        try await sheet.press(.upArrow)
        #expect(editor.draft.text == "blue any(red)" && sheet.focused === list)

        // The list has the same actions for the chosen rule.
        #expect(names(list) == ["Move Down", "Remove Rule"])
        let down = try #require(list.accessibilityCustomActions()?.first)
        #expect(down.handler?() == true)
        #expect(editor.draft.text == "any(red) blue")
        await sheet.settle()
        let again = try await sheet.handle("blue").makeMenu()
        again.performActionForItem(at: 3)
        #expect(editor.draft.text == "any(red blue)")
    }

    /// Space, VoiceOver and a click open the menu. An open one would wait for the user.
    @Test func aClickOnTheHandleOpensTheMenu() async throws {
        let sheet = try MoveWindow("red blue")
        defer { sheet.close() }
        let handle = try await sheet.handle("blue")
        var opened: [[String]] = []
        let method = try #require(class_getInstanceMethod(NSMenu.self, #selector(NSMenu.popUp(positioning:at:in:))))
        let opens: @convention(block) (NSMenu, NSMenuItem?, NSPoint, NSView?) -> Bool = { menu, _, _, _ in
            opened.append(menu.items.map(\.title))
            return true
        }
        let original = method_setImplementation(method, imp_implementationWithBlock(opens))
        defer { method_setImplementation(method, original) }
        let center = sheet.center(of: handle)
        try sheet.send(.leftMouseDown, center, to: handle)
        // The hand is never quite still.
        try sheet.send(.leftMouseDragged, NSPoint(x: center.x + 1, y: center.y), to: handle)
        try sheet.send(.leftMouseUp, center, to: handle)
        #expect(opened.count == 1 && opened.first?.first == "Move Up")
        #expect(try sheet.editor.selectedRow == sheet.editor.draft.id("blue") && sheet.editor.drag.row == nil)
        sheet.focused = handle
        try sheet.press(" ")
        #expect(opened.count == 2)
        #expect(sheet.editor.draft.text == "red blue")
    }

    @Test func aRuleGoesWhereIDropIt() async throws {
        let sheet = try MoveWindow("red any(blue green) yellow")
        defer { sheet.close() }
        let editor = sheet.editor
        func drag(_ name: String, to point: NSPoint) async throws {
            let handle = try await sheet.handle(name)
            try sheet.send(.leftMouseDown, sheet.center(of: handle), to: handle)
            try sheet.send(.leftMouseDragged, point, to: handle)
            await sheet.settle()
        }
        func drop(_ name: String, at point: NSPoint) async throws {
            try sheet.send(.leftMouseUp, point, to: try await sheet.handle(name))
            await sheet.settle()
        }
        func x(_ name: String) async throws -> CGFloat {
            let center = sheet.center(of: try await sheet.handle(name))
            return try #require(editor.drag.area).convert(center, from: nil).x
        }
        // Straight down behind the group, and nothing moves before the drop.
        var point = try sheet.point(row: 5, fromTop: 0.1, x: try await x("red"))
        try await drag("red", to: point)
        #expect(try editor.drag.target?.mark == .line(below: editor.draft.id("green"), depth: 1))
        #expect(editor.draft.text == "red any(blue green) yellow")
        try await drop("red", at: point)
        #expect(editor.draft.text == "any(blue green) red yellow")
        #expect(try editor.drag.row == nil && editor.selectedRow == editor.draft.id("red"))
        let list = try await sheet.list()
        #expect(sheet.focused === list)
        // One level further right, into the group.
        let indent = try await x("green") - x("red")
        point = try sheet.point(row: 4, fromTop: 0.1, x: try await x("yellow") + indent)
        try await drag("yellow", to: point)
        try await drop("yellow", at: point)
        #expect(editor.draft.text == "any(blue green yellow) red")

        // A group into itself.
        point = try sheet.point(row: 3, fromTop: 0.1, x: try await x("any"))
        try await drag("any", to: point)
        #expect(editor.drag.row != nil && editor.drag.target == nil)
        try await drop("any", at: point)
        #expect(editor.draft.text == "any(blue green yellow) red" && editor.drag.row == nil)
    }

    @Test(arguments: ["the list", "the sheet"])
    func escapeOnlyEndsTheDrag(whoGetsIt: String) async throws {
        let sheet = try MoveWindow("red blue green")
        defer { sheet.close() }
        let (model, editor) = (sheet.model, sheet.editor)
        let handle = try await sheet.handle("red")
        try sheet.send(.leftMouseDown, sheet.center(of: handle), to: handle)
        let below = try sheet.point(row: 3, fromTop: 0.9)
        try sheet.send(.leftMouseDragged, below, to: handle)
        try #require(editor.drag.target != nil)
        if whoGetsIt == "the list" { try sheet.press("\u{1b}") } else { #expect(try sheet.pressEscapeForTheSheet()) }
        #expect(editor.drag.row == nil && model.collections.editor === editor)
        // The mouse button is still down.
        try sheet.send(.leftMouseDragged, NSPoint(x: below.x, y: below.y - 1), to: handle)
        #expect(editor.drag.row == nil)
        try sheet.send(.leftMouseUp, below, to: handle)
        #expect(editor.draft.text == "red blue green")
        model.cancelEditing(editor)
        #expect(model.collections.editor == nil, "without changes, it closes")
    }

    /// The scenario "The rows change while I drag". The line stood below the last row, or further
    /// down than there still are rows.
    @Test(arguments: [
        // The group of the rule closes, and later the rule isn't shown.
        ("blue", "← ←", "red any(blue green) yellow all(purple)"),
        ("red", "open", "red any(blue green) yellow all(purple)"),
        // The dragged one, another one and one that takes its group along.
        ("blue", "delete", "red any(green) yellow all(purple)"),
        ("blue", "delete red", "any(blue green) yellow all(purple)"),
        ("purple", "delete", "red any(blue green) yellow"),
        ("blue", "⌥←", "red any(green) blue yellow all(purple)"),
        ("blue", "Add Rule", "red any(blue green) yellow all(purple) red"),
    ])
    func aDragEndsWhenTheRowsChange(name: String, what: String, after: String) async throws {
        let sheet = try MoveWindow("red any(blue green) yellow all(purple)")
        defer { sheet.close() }
        let editor = sheet.editor
        let any = try editor.draft.id("any")
        if what == "open" { editor.setClosed(true, any) }
        let handle = try await sheet.handle(name)
        let below = try sheet.point(row: name == "purple" ? 1 : editor.lines.count - 1, fromTop: name == "purple" ? 0.1 : 0.9)
        try sheet.send(.leftMouseDown, sheet.center(of: handle), to: handle)
        try sheet.send(.leftMouseDragged, below, to: handle)
        await sheet.settle()
        try #require(editor.drag.target != nil)
        switch what {
        case "← ←": for _ in 1...2 { try await sheet.press(.leftArrow, []) }
        case "open":
            editor.selectedRow = any
            try await sheet.press(.rightArrow, [])
        case "delete": try await sheet.press(.delete, [])
        case "delete red":
            editor.selectedRow = try editor.draft.id("red")
            try await sheet.press(.delete, [])
        case "⌥←": try await sheet.press(.leftArrow)
        default: try await sheet.press(what, inRow: 0)
        }
        #expect(editor.drag.row == nil && editor.drag.target == nil)
        #expect(editor.draft.text == after)
        // The button of the mouse is still down.
        try sheet.send(.leftMouseDragged, NSPoint(x: below.x, y: below.y - 5), to: handle)
        await sheet.settle()
        #expect(editor.drag.row == nil)
        try sheet.send(.leftMouseUp, below, to: handle)
        await sheet.settle()
        #expect(editor.draft.text == after)
        #expect(editor.closed == (what == "← ←" ? [any] : []))
    }

    @Test(arguments: [NSRectEdge.minX, .maxX, .minY, .maxY])
    func nothingMovesWhenILetGoOutsideTheList(edge: NSRectEdge) async throws {
        let sheet = try MoveWindow("red blue green")
        defer { sheet.close() }
        let editor = sheet.editor
        let handle = try await sheet.handle("blue")
        let inside = try sheet.point(row: 3, fromTop: 0.9)
        let list = try sheet.visibleList()
        let outside = switch edge {
        case .minX: NSPoint(x: list.minX - 2, y: inside.y)
        case .maxX: NSPoint(x: list.maxX + 2, y: inside.y)
        case .minY: NSPoint(x: inside.x, y: list.minY - 2)
        default: NSPoint(x: inside.x, y: list.maxY + 2)
        }
        for isSeenThere in [true, false] {
            try sheet.send(.leftMouseDown, sheet.center(of: handle), to: handle)
            try sheet.send(.leftMouseDragged, inside, to: handle)
            #expect(editor.drag.target?.place == Place(groupID: 0, index: 3))
            if isSeenThere {
                try sheet.send(.leftMouseDragged, outside, to: handle)
                #expect(editor.drag.row != nil && editor.drag.target == nil, "no line")
            }
            try sheet.send(.leftMouseUp, outside, to: handle)
            #expect(editor.drag.row == nil && editor.draft.text == "red blue green")
        }
        // The free room below the last rule belongs to the list.
        try sheet.send(.leftMouseDown, sheet.center(of: handle), to: handle)
        try sheet.send(.leftMouseDragged, NSPoint(x: inside.x, y: list.minY + 2), to: handle)
        try sheet.send(.leftMouseUp, NSPoint(x: inside.x, y: list.minY + 2), to: handle)
        #expect(editor.draft.text == "red green blue")
    }

    @Test func aDragEndsWithItsWindow() async throws {
        let sheet = try MoveWindow("red blue")
        defer { sheet.close() }
        let handle = try await sheet.handle("red")
        let below = try sheet.point(row: 2, fromTop: 0.9)
        try sheet.send(.leftMouseDown, sheet.center(of: handle), to: handle)
        try sheet.send(.leftMouseDragged, below, to: handle)
        let timer = try #require(handle.scrolling)
        #expect(timer.isValid && sheet.editor.drag.row != nil)
        sheet.close()
        #expect(!timer.isValid && handle.scrolling == nil && sheet.editor.drag.row == nil)
        try sheet.send(.leftMouseUp, below, to: handle)
        #expect(sheet.editor.draft.text == "red blue")
    }

    /// macOS closes the sheet when chidori is asked to quit. With changes, it comes back.
    @Test func aDragEndsWhenMacOSClosesTheSheet() async throws {
        let sheet = try MoveWindow("red blue green")
        defer { sheet.close() }
        let editor = sheet.editor
        editor.move(.up, try editor.draft.id("green"))
        let handle = try await sheet.handle("red")
        try sheet.send(.leftMouseDown, sheet.center(of: handle), to: handle)
        let below = try sheet.point(row: 3, fromTop: 0.9)
        try sheet.send(.leftMouseDragged, below, to: handle)
        try #require(editor.drag.row != nil)
        sheet.model.editorWasDismissed()
        #expect(editor.drag.row == nil && sheet.model.collections.editor === editor)
        try sheet.send(.leftMouseUp, below, to: handle)
        #expect(editor.draft.text == "red green blue")
    }

    /// ⌘Return, also without a change, closes the real sheet.
    @Test func aDragEndsWhenSaveClosesTheSheet() async throws {
        let model = PreviewFixtures.makeCollectionsModel()
        let app = await HostedApp(model)
        defer { app.close() }
        app.window.openForSheets()
        await model.editRules(of: try #require(model.collections.tree?.collections.first))
        let editor = try #require(model.collections.editor)
        await waitUntil { app.window.attachedSheet != nil }
        await app.settle()
        let sheet = try #require(app.window.attachedSheet)
        let handle = try #require(app.views(RuleHandleView.self, in: sheet.contentView).first)
        func send(_ type: NSEvent.EventType, _ y: CGFloat) throws -> NSEvent {
            let center = handle.convert(NSPoint(x: handle.bounds.midX, y: handle.bounds.midY), to: nil)
            return try #require(NSEvent.mouseEvent(
                with: type, location: NSPoint(x: center.x, y: center.y - y), modifierFlags: [], timestamp: 0,
                windowNumber: sheet.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        }
        handle.mouseDown(with: try send(.leftMouseDown, 0))
        handle.mouseDragged(with: try send(.leftMouseDragged, 10))
        let timer = try #require(handle.scrolling)
        #expect(editor.drag.row != nil)
        #expect(sheet.performKeyEquivalent(with: try app.keyEvent(.returnKey, .command)))
        #expect(model.collections.editor == nil)
        await waitUntil { app.window.attachedSheet == nil }
        await waitUntil { !timer.isValid }
        #expect(editor.drag.row == nil && !editor.hasChanges)
    }

    @Test func voiceOverSaysEachTimeWhyAGroupCantGoDeeper() async throws {
        let deepest = String(repeating: "all(", count: 8) + "red" + String(repeating: ")", count: 8)
        let sheet = try MoveWindow("any(green) \(deepest)")
        defer { sheet.close() }
        sheet.focused = try await sheet.list()
        sheet.editor.selectedRow = try sheet.editor.draft.id("all")
        await sheet.settle()
        let announcements = RecordedAnnouncements()
        defer { announcements.stop() }
        let why = MessageKind.problem.spoken("It can't go there, because groups can only be in 10 levels.")
        for _ in 1...3 {
            try await sheet.press(.rightArrow)
            #expect(announcements.said().joined().ranges(of: why).count == 1)
        }
    }

    /// Near the edge the rule can still be dropped, and beyond it the list only scrolls.
    @Test(arguments: [-5, 20])
    func theListScrollsWhileIDrag(beyondTheEdge distance: CGFloat) async throws {
        let sheet = try MoveWindow(Array(repeating: "blue", count: 40).joined(separator: " ") + " red", height: 400)
        defer { sheet.close() }
        let area = try await { () -> NSView in await sheet.settle(); return try #require(sheet.editor.drag.area) }()
        let blue = try await sheet.handle("blue")
        #expect(!area.visibleRect.contains(NSPoint(x: 1, y: area.bounds.maxY - 1)))
        try sheet.send(.leftMouseDown, sheet.center(of: blue), to: blue)
        let list = try sheet.visibleList()
        let below = NSPoint(x: list.minX + 20, y: list.minY - distance)
        try sheet.send(.leftMouseDragged, below, to: blue)
        // The mouse rests there.
        await waitUntil { area.visibleRect.maxY >= area.bounds.maxY - 1 }
        await sheet.settle()
        #expect((sheet.editor.drag.target == nil) == (distance > 0))
        try sheet.send(.leftMouseUp, NSPoint(x: below.x, y: list.minY + 5), to: blue)
        #expect(sheet.editor.draft.text.hasSuffix("red blue"))
        // The moved one is in view.
        await sheet.settle()
        let row = try #require(sheet.editor.drag.frames[sheet.editor.selectedRow])
        #expect(row.minY > 1_000)
        #expect(area.visibleRect.intersects(row))

        // And up again.
        let last = try await sheet.handle("red")
        try sheet.send(.leftMouseDown, sheet.center(of: last), to: last)
        try sheet.send(.leftMouseDragged, NSPoint(x: below.x, y: list.maxY + distance), to: last)
        await waitUntil { area.visibleRect.minY <= 1 }
        try sheet.send(.leftMouseUp, NSPoint(x: below.x, y: list.maxY - 5), to: last)
        #expect(sheet.editor.draft.text.hasPrefix("red blue"))
    }

    @Test func theMovedRuleStaysInView() async throws {
        let sheet = try MoveWindow(Array(repeating: "blue", count: 40).joined(separator: " ") + " red", height: 400)
        defer { sheet.close() }
        let editor = sheet.editor
        let red = try editor.draft.id("red")
        await sheet.settle()
        let area = try #require(editor.drag.area)
        // The list scrolls to it when it is chosen, and then again only because it moves.
        editor.selectedRow = red
        await sheet.settle()
        for index in [0, 41] {
            editor.move(red, to: Place(groupID: 0, index: index))
            await sheet.settle()
            let row = try #require(editor.drag.frames[red])
            #expect(index == 0 ? row.minY < 100 : row.minY > 1_000)
            #expect(area.visibleRect.contains(row), "\(index)")
        }
    }

    @Test func handlesAreOffWhileASaveWaits() async throws {
        let sheet = try MoveWindow("red blue")
        defer { sheet.close() }
        let handle = try await sheet.handle("blue")
        #expect(handle.isEnabled)
        _ = sheet.editor.beginSaving(hasToWait: true)
        await sheet.settle()
        #expect(!handle.isEnabled && handle.accessibilityCustomActions()?.isEmpty == true)
        try sheet.send(.leftMouseDown, sheet.center(of: handle), to: handle)
        try sheet.send(.leftMouseDragged, try sheet.point(row: 0, fromTop: 0.1), to: handle)
        #expect(sheet.editor.drag.row == nil)
        try sheet.send(.leftMouseUp, .zero, to: handle)
        sheet.focused = try await sheet.list()
        try await sheet.press(.upArrow)
        #expect(sheet.editor.draft.text == "red blue")
    }
}

// MARK: - The number of photos

@MainActor
@Test func anotherOrderIsntCountedAgain() async throws {
    let (_, editor) = try makeEditor("red any(blue green)")
    var counted: [String] = []
    editor.matches.wait = { _ in }
    editor.startCounting { _ in
        counted.append(editor.draft.text)
        return .count(RuleMatchCount(total: counted.count, unsupportedCount: 0))
    }
    await waitUntil { !editor.matches.isCounting }
    editor.move(.up, try editor.draft.id("green"))
    editor.move(.up, try editor.draft.id("any"))
    #expect(editor.draft.text == "any(green blue) red" && !editor.matches.isCounting)
    editor.move(.intoGroupAbove, try editor.draft.id("red"))
    #expect(editor.matches.isCounting)
    await waitUntil { !editor.matches.isCounting }
    #expect(counted == ["red any(blue green)", "any(green blue red)"])
}
#endif
