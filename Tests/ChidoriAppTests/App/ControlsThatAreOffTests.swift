// Scenarios: "The rules can't be changed while saving waits" in
// features/collections/edit-smart-collections.feature
#if DEBUG
import AppKit
import SwiftUI
import Testing
@testable import ChidoriApp

/// chidori's own AppKit controls that note when they are turned off.
enum OwnControl: CaseIterable {
    case ruleButton, keywordField
}

/// What a view around the control decides.
@MainActor
@Observable
private final class Surroundings {
    var isAreaOff = false
    var isControlOn = true
    /// A new one draws the control again.
    var name = "Before"
}

private struct ControlInArea: View {
    let control: OwnControl
    let surroundings: Surroundings
    @State private var ruleFocus = RuleFocus()
    @State private var fieldFocus = KeywordFieldFocus()

    var body: some View {
        Group {
            switch control {
            case .ruleButton:
                RuleButton(
                    label: surroundings.name, look: .symbol("plus"),
                    place: RulePlace(focus: ruleFocus, row: 0, column: 0), action: {})
            case .keywordField:
                KeywordTextField(
                    text: "", label: surroundings.name, help: "", focus: fieldFocus,
                    onChange: { _ in }, onMove: { _ in false }, onReturn: {},
                    onDelete: { false }, onEscape: {}, onLeave: {})
            }
        }
        .disabled(!surroundings.isControlOn)
        .disabled(surroundings.isAreaOff)
    }
}

/// The control in a window that is never shown.
@MainActor
private final class ControlWindow {
    let surroundings = Surroundings()
    private let window = PretendWindow(
        contentRect: NSRect(x: 0, y: 0, width: 200, height: 100), styleMask: .borderless, backing: .buffered,
        defer: true)

    init(_ control: OwnControl) {
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: ControlInArea(control: control, surroundings: surroundings))
    }

    /// The control after SwiftUI has drawn every change.
    func control() async throws -> NSControl {
        await waitUntilMainThreadIsIdle()
        window.layoutIfNeeded()
        await waitUntilMainThreadIsIdle()
        func all(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(all) }
        let control = all(try #require(window.contentView)).lazy.compactMap { $0 as? NSControl }.first
        return try #require(control)
    }

    func close() {
        window.contentView = nil
        window.close()
    }
}

@MainActor
@Test(arguments: OwnControl.allCases)
func aControlStaysOffWithItsAreaWhenItIsDrawnAgain(_ control: OwnControl) async throws {
    let window = ControlWindow(control)
    defer { window.close() }
    try #require(try await window.control().isEnabled)
    window.surroundings.isAreaOff = true
    #expect(try await !window.control().isEnabled)
    window.surroundings.name = "After"
    let drawnAgain = try await window.control()
    try #require(drawnAgain.accessibilityLabel() == "After")
    #expect(!drawnAgain.isEnabled)
    window.surroundings.isAreaOff = false
    #expect(try await window.control().isEnabled)
}

@MainActor
@Test(arguments: OwnControl.allCases)
func aControlThatIsOffItselfStaysOffWhenItsAreaGoesOn(_ control: OwnControl) async throws {
    let window = ControlWindow(control)
    defer { window.close() }
    window.surroundings.isControlOn = false
    try #require(try await !window.control().isEnabled)
    window.surroundings.isAreaOff = true
    #expect(try await !window.control().isEnabled)
    window.surroundings.isAreaOff = false
    #expect(try await !window.control().isEnabled)
    window.surroundings.isControlOn = true
    #expect(try await window.control().isEnabled)
}
#endif
