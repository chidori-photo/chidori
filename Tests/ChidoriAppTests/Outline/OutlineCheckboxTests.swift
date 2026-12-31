// Covers a part of the boxes in features/labeling/keyword-list.feature. KeywordPressTests has the rest, in a
// window that takes clicks.
import AppKit
import Testing
@testable import ChidoriApp

/// AppKit uses the view of a row again for others, also while the mouse button is down.
@MainActor
@Test(arguments: [1, 2])
func aPressEndsOnlyOnTheNodeWhereItBegan(next: Int) throws {
    let view = OutlineCheckboxView()
    var (began, ended): ([Int], [Int]) = ([], [])
    func show(_ node: Int) {
        let checkbox = OutlineCheckbox(
            mark: .off, isEnabled: true, label: "\(node)", unknownMark: "", spokenNames: [], help: "")
        view.show(checkbox, of: node) {
            began.append(node)
            return { ended.append(node) }
        }
    }
    let button = try #require(view.subviews.lazy.compactMap { $0 as? NSButton }.first)
    // What AppKit sends when the mouse button goes down on the box, and when it goes up there.
    func begin() { _ = button.perform(NSSelectorFromString("beginPress")) }
    func end() { button.sendAction(button.action, to: button.target) }

    show(1)
    begin()
    show(next)
    end()
    #expect(began == [1] && ended == (next == 1 ? [1] : []))
    // The next press is about what is there now, and only its own end does something.
    begin()
    end()
    end()
    #expect(began == [1, next] && ended == (next == 1 ? [1, 1] : [2]))
}
