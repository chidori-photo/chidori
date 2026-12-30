import AppKit

/// What the checkbox before the name of a node shows, in a tree whose rows have one in place of a symbol.
struct OutlineCheckbox: Equatable {
    /// macOS has no box for something that is only true for what is inside a node, so that one has a dot
    /// in an empty box.
    enum Mark { case on, mixed, dot, off }

    /// Nil if nobody knows it.
    let mark: Mark?
    /// Whether it can be clicked. One that can't is paler than an empty one.
    let isEnabled: Bool
    /// For VoiceOver, which reads the mark after it.
    let label: String
    /// What VoiceOver reads if nobody knows the mark.
    let unknownMark: String
    /// What Voice Control calls it.
    let spokenNames: [String]
    /// The tooltip.
    let help: String
}

/// The checkboxes of a tree, and what they do.
struct OutlineCheckboxes<ID> {
    let checkbox: @MainActor (ID) -> OutlineCheckbox
    /// Runs when a press on a box begins, and returns what its end does.
    let startPress: @MainActor (ID) -> () -> Void
}

/// AppKit's checkbox in the row of a tree, with a line around it.
///
/// It is larger than what macOS draws, so that clicks right beside the box count too.
@MainActor
final class OutlineCheckboxView: NSView {
    static let side: CGFloat = 20

    private let button = PressedCheckbox()
    private let outline = CheckboxOutline(frame: NSRect(x: 2, y: 2, width: 16, height: 16))

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: Self.side, height: Self.side))
        button.frame = bounds
        addSubview(button)
        addSubview(outline)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    /// AppKit hands on the click on a box that is off. The row would take it for one on the name.
    override func mouseDown(with event: NSEvent) {}

    /// - Parameters:
    ///   - node: Which one it is about. A press that began on another one ends without doing anything:
    ///     AppKit uses the view of a row again for others, also while the mouse button is down.
    ///   - startPress: See `OutlineCheckboxes`.
    func show(_ checkbox: OutlineCheckbox, of node: AnyHashable, startPress: @escaping () -> () -> Void) {
        button.node = node
        button.startPress = startPress
        button.shownState = switch checkbox.mark {
        case .on: .on
        case .mixed: .mixed
        case .dot, .off, nil: .off
        }
        button.unknownMark = checkbox.mark == nil ? checkbox.unknownMark : nil
        button.isEnabled = checkbox.isEnabled
        button.toolTip = checkbox.help
        button.setAccessibilityLabel(checkbox.label)
        button.setAccessibilityUserInputLabels(checkbox.spokenNames)
        outline.isHidden = !checkbox.isEnabled
        outline.hasDot = checkbox.mark == .dot
    }

    /// Blue is only for what is selected, so the box has the color of the text.
    func setColor(_ color: NSColor) {
        // For a checked box and a dash. macOS chooses a check mark that is clear on it.
        button.bezelColor = color
        outline.color = color
    }
}

/// A checkbox that asks at the start of a press what its end will do: that depends on what the user saw
/// then. It never changes its state by itself, because a click can be refused.
private final class PressedCheckbox: NSButton {
    override class var cellClass: AnyClass? {
        get { CheckboxCell.self }
        set {}
    }

    var node: AnyHashable? {
        didSet { if node != oldValue { endPress = {} } }
    }
    /// Returns what the end of the press does.
    var startPress: () -> () -> Void = { {} }
    var shownState = StateValue.off {
        didSet { state = shownState }
    }
    var unknownMark: String?
    private var endPress: () -> Void = {}

    init() {
        super.init(frame: .zero)
        setButtonType(.switch)
        title = ""
        imagePosition = .imageOnly
        allowsMixedState = true
        // Otherwise VoiceOver would get the cell, AppKit's older half of a button, and nothing
        // of what this class says about itself.
        setAccessibilityElement(true)
        setAccessibilityRole(.checkBox)
        target = self
        action = #selector(finishPress)
        // The mouse button went down on the box. While it is held, the app goes on: keys, changes
        // that are undone and photos that are read all come in between. If it goes up outside of the
        // box, there is no `action`, and the next press starts anew.
        addTarget(self, action: #selector(beginPress), for: .trackingBegan)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    @objc private func beginPress() { endPress = startPress() }

    @objc private func finishPress() {
        // macOS has gone on to the next state.
        state = shownState
        let end = endPress
        endPress = {}
        end()
    }

    /// Space, with Keyboard Navigation. macOS calls this only once while the key is held down.
    /// `super` would hold up the main thread to show a pressed box.
    override func performClick(_ sender: Any?) {
        if isEnabled {
            beginPress()
            finishPress()
        }
    }

    /// VoiceOver and Voice Control.
    override func accessibilityPerformPress() -> Bool {
        performClick(nil)
        return isEnabled
    }

    /// VoiceOver's key for the context menu. macOS would only ask this view, but the menu belongs to
    /// the list around it.
    override func accessibilityPerformShowMenu() -> Bool {
        guard let click = rightClickForVoiceOver() else {
            return false
        }
        let views = sequence(first: self as NSView, next: \.superview)
        guard let (owner, menu) = views.lazy.compactMap({ view in view.menu(for: click).map { (view, $0) } }).first else {
            return false
        }
        return openForVoiceOver(menu, tellingTo: owner)
    }

    /// The numbers that macOS has for a checkbox: 2 is the dash, which VoiceOver calls "mixed".
    override func accessibilityValue() -> Any? {
        unknownMark ?? (shownState == .mixed ? 2 : shownState.rawValue)
    }
}

/// Draws the box in a highlighted row as in all others, only with the color that it gets. AppKit would give an
/// empty one a pale area there, on which its white line is hard to see.
private final class CheckboxCell: NSButtonCell {
    override var backgroundStyle: NSView.BackgroundStyle {
        get { .normal }
        set {}
    }
}

/// Lies over a checkbox that can be clicked. macOS draws an empty one as a pale area without an
/// edge, with a contrast of only 1.2 to 1. One that is off stays like that, so the two differ.
private final class CheckboxOutline: NSView {
    var color = NSColor.labelColor {
        didSet { if color != oldValue { needsDisplay = true } }
    }
    var hasDot = false {
        didSet { if hasDot != oldValue { needsDisplay = true } }
    }

    /// The clicks are for the box.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// AppKit calls it again when light changes to dark or back.
    override func draw(_ dirtyRect: NSRect) {
        color.set()
        // Half of the line is on each side of the path.
        let line = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 4.5, yRadius: 4.5)
        line.stroke()
        if hasDot { NSBezierPath(ovalIn: bounds.insetBy(dx: 5, dy: 5)).fill() }
    }
}
