#if DEBUG
import AppKit
import Testing
@testable import ChidoriApp

/// Caps Lock is a modifier too, and changes nothing about ⌘⌫. Any other one makes it another key.
@MainActor
@Test(arguments: [
    (.command, true), ([.command, .capsLock], true), ([], false), ([.command, .option], false),
    ([.command, .shift], false),
] as [(NSEvent.ModifierFlags, Bool)])
func commandDeleteAlsoWorksWithCapsLock(modifiers: NSEvent.ModifierFlags, deletes: Bool) throws {
    let list = OutlineListView()
    var count = 0
    list.onCommandDelete = { count += 1 }
    // Where nobody wants the key, AppKit would make its error sound without this.
    let next = SilentResponder()
    list.nextResponder = next
    list.keyDown(with: try #require(NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: 0, context: nil,
        characters: "\u{7F}", charactersIgnoringModifiers: "\u{7F}", isARepeat: false, keyCode: 51)))
    #expect(count == (deletes ? 1 : 0))
}

private final class SilentResponder: NSResponder {
    override func keyDown(with event: NSEvent) {}
    override func noResponder(for eventSelector: Selector) {}
}
#endif
