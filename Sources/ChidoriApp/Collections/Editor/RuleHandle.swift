import AppKit
import SwiftUI

/// Where the user takes hold of a rule or a group to drag it. A click, Space or VoiceOver opens a
/// menu with the same moves, for everyone who can't drag.
struct RuleHandle: NSViewRepresentable {
    let label: String
    let place: RulePlace
    /// How much further in each level is.
    let level: CGFloat
    let editor: CollectionEditor

    fileprivate var drag: RuleDrag { editor.drag }

    func makeNSView(context: Context) -> RuleHandleView {
        let button = RuleHandleView()
        button.isBordered = false
        button.imagePosition = .imageOnly
        button.image = NSImage(systemSymbolName: "line.3.horizontal", accessibilityDescription: nil)
        button.toolTip = EditorText.handleHelp
        button.target = button
        button.action = #selector(RuleHandleView.openMenu)
        return button
    }

    func updateNSView(_ button: RuleHandleView, context: Context) {
        place.focus.register(button, row: place.row, column: place.column)
        button.handle = self
        button.setAccessibilityLabel(label)
    }
}

/// Something that can be done with a row.
struct RuleAction {
    let title: String
    let isPossible: Bool
    /// The arrow key that does the same with Option, or nil.
    var key: NSEvent.SpecialKey?
    let run: @MainActor () -> Void
}

@MainActor
extension [RuleAction] {
    /// Those that are possible.
    var forVoiceOver: [NSAccessibilityCustomAction] {
        filter(\.isPossible).map { action in
            NSAccessibilityCustomAction(name: action.title) {
                action.run()
                return true
            }
        }
    }
}

final class RuleHandleView: NSButton {
    var handle: RuleHandle?
    /// Where the user pressed the button of the mouse, in the coordinates of `RuleDrag.area`.
    private var start: CGPoint?
    private var lastEvent: NSEvent?
    /// Scrolls on while the pointer rests at the edge of the list. Nil before a drag, and still
    /// there, but stopped, after one that ended before the button of the mouse went up.
    private(set) var scrolling: Timer?

    /// SwiftUI turns it off with everything around it, such as while a save waits.
    override var isEnabled: Bool {
        willSet {
            if isEnabled, !newValue, window?.firstResponder === self {
                Task { [focus = handle?.place.focus] in focus?.returnToList() }
            }
        }
    }

    override var acceptsFirstResponder: Bool { isEnabled }

    override func resetCursorRects() {
        if isEnabled { addCursorRect(bounds, cursor: .openHand) }
    }

    override func keyDown(with event: NSEvent) {
        if let handle, let step = RuleListView.move(event) {
            handle.editor.move(step, handle.place.row)
            handle.place.focus.returnToList()
        } else if handle?.place.focus.handle(event, from: self) != true {
            super.keyDown(with: event)
        }
    }

    // MARK: - Dragging

    override func mouseDown(with event: NSEvent) {
        guard isEnabled, let handle else { return }
        start = point(of: event)
        handle.editor.selectedRow = handle.place.row
        handle.place.focus.returnToList()
    }

    override func mouseDragged(with event: NSEvent) {
        guard let handle, let start, let now = point(of: event) else { return }
        if handle.drag.row == nil {
            // The hand is never quite still during a click.
            guard scrolling == nil, hypot(now.x - start.x, now.y - start.y) >= 3 else { return }
            handle.drag.begin(handle.place.row)
            scrolling = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] timer in
                let goesOn = MainActor.assumeIsolated { self?.scroll() ?? false }
                if !goesOn { timer.invalidate() }
            }
        }
        NSCursor.closedHand.set()
        aim(at: event)
    }

    /// Looks where the rule would go: nowhere while the pointer is outside the visible list.
    private func aim(at event: NSEvent) {
        lastEvent = event
        // Something else, such as Escape, can end a drag before the button of the mouse does.
        guard let handle, handle.drag.row != nil, let start, let now = point(of: event) else { return }
        guard list?.contains(now) == true else {
            handle.drag.leave()
            return
        }
        handle.drag.move(
            from: start, to: now, level: handle.level, in: handle.editor.draft, closed: handle.editor.closed)
    }

    /// Scrolls near the upper and lower edge of the list and beyond them, faster the further out
    /// the pointer is. AppKit's `autoscroll` does so only beyond them, where nothing can go.
    ///
    /// - Returns: False once the drag is over.
    private func scroll() -> Bool {
        guard let handle, handle.drag.row != nil, let lastEvent, let now = point(of: lastEvent), let list,
              let area = handle.drag.area else { return false }
        let (above, below) = (list.minY + Self.edge - now.y, now.y - (list.maxY - Self.edge))
        let step = min(max(above, below), 40)
        guard step > 0 else { return true }
        let next = CGRect(x: 0, y: above > below ? list.minY - step : list.maxY, width: 1, height: step)
            .intersection(area.bounds)
        if !next.isEmpty {
            area.scrollToVisible(next)
            aim(at: lastEvent)
        }
        return true
    }

    /// So near the edge, the list scrolls.
    private static let edge: CGFloat = 20

    /// The visible part of the list, in the coordinates of `RuleDrag.area`.
    private var list: CGRect? {
        guard let area = handle?.drag.area, let clip = area.enclosingScrollView?.contentView else { return nil }
        return area.convert(clip.bounds, from: clip)
    }

    override func mouseUp(with event: NSEvent) {
        defer { letGo() }
        guard let handle, start != nil else { return }
        if scrolling == nil {
            openMenu()
            return
        }
        aim(at: event)
        if handle.drag.row != nil, let place = handle.drag.end() {
            handle.editor.move(handle.place.row, to: place)
        }
    }

    /// Its row or the whole sheet can go while the button of the mouse is down, and then nobody
    /// tells this view when it goes up.
    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        guard newWindow == nil else { return }
        if scrolling != nil { handle?.drag.end() }
        letGo()
    }

    private func letGo() {
        start = nil
        lastEvent = nil
        scrolling?.invalidate()
        scrolling = nil
    }

    private func point(of event: NSEvent) -> CGPoint? {
        handle?.drag.area?.convert(event.locationInWindow, from: nil)
    }

    // MARK: - The menu

    /// Worked out only when somebody asks: each tries a move, and there can be 200 rows.
    private var actions: [RuleAction] { handle.map { $0.editor.actions(for: $0.place.row) } ?? [] }

    override func accessibilityCustomActions() -> [NSAccessibilityCustomAction]? { actions.forVoiceOver }

    @objc func openMenu() {
        makeMenu().popUp(positioning: nil, at: NSPoint(x: 0, y: bounds.maxY), in: self)
    }

    func makeMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        for action in actions {
            let item = ActionItem(action)
            if let key = action.key {
                item.keyEquivalent = String(key.unicodeScalar)
                item.keyEquivalentModifierMask = .option
            }
            menu.addItem(item)
        }
        return menu
    }

    @MainActor
    private final class ActionItem: NSMenuItem {
        private let run: @MainActor () -> Void

        init(_ action: RuleAction) {
            run = action.run
            super.init(title: action.title, action: #selector(choose), keyEquivalent: "")
            target = self
            isEnabled = action.isPossible
        }

        @available(*, unavailable)
        required init(coder: NSCoder) { fatalError("chidori doesn't archive menus") }

        @objc private func choose() { run() }
    }
}

/// Behind the rows inside what scrolls, so that a drag knows where the pointer is among them.
struct RuleDragArea: NSViewRepresentable {
    let drag: RuleDrag

    func makeNSView(context: Context) -> NSView {
        let view = FlippedView()
        drag.area = view
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {}

    /// Its coordinates go down from the top, as SwiftUI's do.
    private final class FlippedView: NSView {
        override var isFlipped: Bool { true }
    }
}
