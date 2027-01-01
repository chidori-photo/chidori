// Scenarios: "Keywords by typing" in features/browsing/filter-bar.feature, "The places that fit" in
// features/labeling/move-keyword.feature, and the keyword in features/collections/edit-smart-collections.feature
#if DEBUG
import AppKit
import SwiftUI
import Testing
import ChidoriDomain
@testable import ChidoriApp

/// Where a keyword is found by typing.
enum KeywordFinderPlace: CaseIterable {
    case filter, rule, move
}

/// Takes every key while the field has marked text, as the input method for Japanese does to
/// choose characters. A test can't switch the user's keyboard, so this takes the place of what
/// hands the keys to it.
private final class PretendInputMethod: NSTextInputContext {
    @MainActor static var keys: [UInt16] = []

    override func handleEvent(_ event: NSEvent) -> Bool {
        guard client.hasMarkedText() else { return super.handleEvent(event) }
        let key = event.keyCode
        MainActor.assumeIsolated { Self.keys.append(key) }
        return true
    }
}

/// One of the three places in a window that nobody sees, with its field ready for typing.
@MainActor
private final class FinderWindow {
    let model: AppModel
    let window = PretendWindow(
        contentRect: NSRect(x: 0, y: 0, width: 400, height: 420), styleMask: .titled, backing: .buffered, defer: false)
    /// What was chosen for the rule.
    private var chosenForRule: [Int64] = []
    private let moved: Int64

    /// The sheet of Move Keyword… as `movesKeywords` shows it.
    private struct Sheet: View {
        let model: AppModel
        var body: some View {
            if let moving = model.keywordList.moving { MoveKeywordView(model: model, moving: moving) }
        }
    }

    init(_ place: KeywordFinderPlace, adding typed: String = "") async throws {
        (model, _) = try makeKeywordModel()
        model.probeFilter { _, _ in [] }
        if !typed.isEmpty { try model.createKeywords(typed) }
        await model.readKeywordTree()
        moved = try model.keywordID("Italy")
        window.isReleasedWhenClosed = false
        window.pixelsPerPoint = 2
        describeScrolledContent()
        let view: any View = switch place {
        case .filter: FilterKeywordList(model: model)
        case .rule:
            KeywordFinder(
                keywords: model.keywordTree, fieldName: "Keyword for the rule",
                onChoose: { [weak self] in self?.chosenForRule.append($0) }, onClose: {}
            )
            .padding(12)
            .frame(width: 320)
        case .move: Sheet(model: model)
        }
        if place == .move { model.startMovingKeyword(moved) }
        window.contentView = NSHostingView(rootView: AnyView(view).environment(\.accessibilityEnabled, true))
        window.isInFront = true
        await waitUntil {
            self.window.layoutIfNeeded()
            return self.window.firstResponder is NSTextView
        }
    }

    var editor: NSTextView {
        get throws { try #require(window.firstResponder as? NSTextView) }
    }

    func type(_ text: String) async throws {
        try editor.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
        await settle()
    }

    func press(_ key: HostedApp.Key, isRepeat: Bool = false) async throws {
        let event = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: key.flags, timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, characters: key.characters,
            charactersIgnoringModifiers: key.characters, isARepeat: isRepeat, keyCode: key.code))
        NSApplication.shared.setValue(event, forKey: "currentEvent")
        defer { NSApplication.shared.setValue(nil, forKey: "currentEvent") }
        window.sendEvent(event)
        await settle()
    }

    func settle() async {
        for _ in 0..<3 {
            window.layoutIfNeeded()
            await waitUntilMainThreadIsIdle()
        }
    }

    /// The rows, and which of them Return would choose.
    func rows() -> [(name: String, isNext: Bool)] {
        var found: [(String, Bool)] = []
        func collect(_ element: NSObject) {
            guard element.responds(to: NSSelectorFromString("accessibilityRole")) else { return }
            if element.value(forKey: "accessibilityRole") as? String == "AXButton" {
                found.append((["accessibilityLabel", "accessibilityTitle"].lazy
                    .compactMap { element.value(forKey: $0) as? String }.first { !$0.isEmpty } ?? "",
                    element.value(forKey: "accessibilitySelected") as? Bool == true))
            }
            (element.value(forKey: "accessibilityChildren") as? [NSObject] ?? []).forEach(collect)
        }
        window.contentView.map(collect)
        return found
    }

    var next: [String] { rows().filter(\.isNext).map(\.name) }

    /// What was chosen so far: for the filter, for the rule, or as the place of the keyword.
    var chosen: [Int64] {
        Array(model.filtering.chosen.keywordIDs) + chosenForRule
            + (model.keywordTree?.keyword(id: moved)?.parentID.map { [$0] } ?? [])
    }

    func close() {
        window.contentView = nil
        window.close()
    }
}

extension WindowTests {
    /// Issue #1186.
    @Test(arguments: KeywordFinderPlace.allCases)
    func anInputMethodGetsReturnAndTheArrowsFirst(place: KeywordFinderPlace) async throws {
        let finder = try await FinderWindow(place, adding: "Family 1, Family 2")
        defer { finder.close() }
        try await finder.type("fam")
        try #require(finder.next == ["Family"])
        let editor = try finder.editor
        object_setClass(editor.inputContext, PretendInputMethod.self)
        PretendInputMethod.keys = []
        editor.setMarkedText("i", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        await finder.settle()
        try #require(finder.next == ["Family"])
        for key in [HostedApp.Key.down, .up, .down, .returnKey] { try await finder.press(key) }
        #expect(PretendInputMethod.keys == [125, 126, 125, 36])
        #expect(finder.next == ["Family"])
        #expect(editor.hasMarkedText() && editor.string == "fami", "\(editor.string)")
        #expect(finder.chosen.isEmpty)
    }

    /// Such as the Return that opened the list, held down.
    @Test(arguments: KeywordFinderPlace.allCases)
    func returnThatIsHeldDownChoosesNothing(place: KeywordFinderPlace) async throws {
        let finder = try await FinderWindow(place)
        defer { finder.close() }
        try await finder.type("fam")
        try await finder.press(.returnKey, isRepeat: true)
        await finder.model.newestChange?.value
        #expect(finder.chosen.isEmpty)
        #expect(finder.next == ["Family"])
        try await finder.press(.returnKey)
        await finder.model.newestChange?.value
        #expect(finder.chosen == [try finder.model.keywordID("Family")])
    }

    @Test func escapeClosesTheFilterListAndChoosesNothing() async throws {
        let finder = try await FinderWindow(.filter)
        defer { finder.close() }
        finder.model.filtering.isChoosingKeywords = true
        try await finder.type("fam")
        try await finder.press(.escape)
        #expect(!finder.model.filtering.isChoosingKeywords)
        #expect(finder.chosen.isEmpty)
    }

    @Test(arguments: KeywordFinderPlace.allCases)
    func aLongListSaysHowManyMoreThereAre(place: KeywordFinderPlace) async throws {
        let finder = try await FinderWindow(place, adding: (1...12).map { "Boat \($0)" }.joined(separator: ","))
        defer { finder.close() }
        try await finder.type("boat")
        #expect(finder.rows().filter { $0.name.hasPrefix("Boat ") }.count == 8)
        #expect(ExposedElement(try #require(finder.window.contentView)).all.map(\.text).contains(KeywordText.hidden(4)))
    }
}
#endif
