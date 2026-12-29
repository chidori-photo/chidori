import AppKit
import SwiftUI
import ChidoriDomain

/// Which view has the keyboard in the editor's list of rules: the list itself, or one of the
/// controls in a row.
///
/// The controls are AppKit's own. SwiftUI's take the keyboard only while Keyboard Navigation is on
/// in System Settings, and the rules have to work without that. Every key that a control doesn't
/// need itself comes here.
@MainActor
final class RuleFocus {
    /// A reference that doesn't keep the view alive.
    private struct Control {
        weak var view: NSView?
        let column: Int
    }

    weak var list: RuleListView?
    private var controls: [Int: [Control]] = [:]

    /// - Parameter column: Its place in the row, from left to right.
    func register(_ view: NSView, row: Int, column: Int) {
        for (other, _) in controls {
            controls[other]?.removeAll { $0.view == nil || $0.view === view }
        }
        controls[row, default: []].append(Control(view: view, column: column))
    }

    /// Those that can be used now.
    private func views(in row: Int) -> [NSView] {
        (controls[row] ?? []).sorted { $0.column < $1.column }.compactMap(\.view)
            .filter { $0.window != nil && ($0 as? NSControl)?.isEnabled != false }
    }

    func enter(_ row: Int) {
        // The handle comes before it, but Return is for changing the rule. ⇧Tab goes to the handle.
        let values = (controls[row] ?? []).filter { $0.column != RulePlace.handleColumn }.map(\.view)
        if let first = views(in: row).first(where: values.contains) { first.window?.makeFirstResponder(first) }
    }

    /// Goes to the text field of a row, with all of its text selected.
    ///
    /// - Returns: False if it has none that can be used now.
    func enterText(of row: Int) -> Bool {
        guard let field = views(in: row).first(where: { $0 is NSTextField }) else { return false }
        return field.window?.makeFirstResponder(field) == true
    }

    func returnToList() { list?.window?.makeFirstResponder(list) }

    /// The next or previous control of the row. After the last one comes the list.
    func step(from view: NSView, forward: Bool) {
        guard let row = controls.first(where: { $0.value.contains { $0.view === view } })?.key else { return }
        let views = views(in: row)
        guard let index = views.firstIndex(where: { $0 === view }),
              views.indices.contains(index + (forward ? 1 : -1)) else {
            returnToList()
            return
        }
        let next = views[index + (forward ? 1 : -1)]
        next.window?.makeFirstResponder(next)
    }

    /// - Returns: Whether the key was for the way between the controls.
    func handle(_ event: NSEvent, from view: NSView) -> Bool {
        guard event.modifierFlags.isDisjoint(with: [.command, .control, .option]) else { return false }
        switch event.charactersIgnoringModifiers {
        case "\t": step(from: view, forward: !event.modifierFlags.contains(.shift))
        case "\u{19}": step(from: view, forward: false)
        case "\u{1b}": returnToList()
        case " " where !event.isARepeat:
            // Both leave this key to their window, where it does nothing without Keyboard Navigation.
            switch view {
            case let menu as NSPopUpButton: menu.performClick(nil)
            // `performClick` would flash the button first and hold up the main thread for that.
            case let button as NSButton: button.sendAction(button.action, to: button.target)
            default: return false
            }
        default: return false
        }
        return true
    }
}

/// Behind the rows. It has the keyboard while the arrow keys go through them, and VoiceOver reads
/// the chosen row as its value.
final class RuleListView: NSView {
    enum Key {
        case step(CollectionEditor.Step), move(RuleDraft.MoveStep), enter, remove, escape
    }

    var onKey: ((Key) -> Void)?
    var onFocus: ((Bool) -> Void)?
    var actions: (() -> [RuleAction])?

    override func accessibilityCustomActions() -> [NSAccessibilityCustomAction]? { actions?().forVoiceOver }

    override var acceptsFirstResponder: Bool { true }
    override var canBecomeKeyView: Bool { true }
    // SwiftUI draws the frame around the chosen row.
    override var focusRingType: NSFocusRingType {
        get { .none }
        set {}
    }

    override func becomeFirstResponder() -> Bool {
        onFocus?(true)
        return true
    }

    override func resignFirstResponder() -> Bool {
        onFocus?(false)
        return true
    }

    /// The move for an arrow key with Option.
    static func move(_ event: NSEvent) -> RuleDraft.MoveStep? {
        guard event.modifierFlags.intersection([.command, .control, .option, .shift]) == .option else { return nil }
        return RuleDraft.MoveStep.allCases.first { $0.key == event.specialKey }
    }

    override func keyDown(with event: NSEvent) {
        if let step = Self.move(event) {
            onKey?(.move(step))
            return
        }
        guard event.modifierFlags.isDisjoint(with: [.command, .control, .option]), let key = Self.key(event) else {
            super.keyDown(with: event)
            return
        }
        onKey?(key)
    }

    private static func key(_ event: NSEvent) -> Key? {
        switch event.specialKey {
        case .upArrow: .step(.up)
        case .downArrow: .step(.down)
        case .rightArrow: .step(.into)
        case .leftArrow: .step(.out)
        case .carriageReturn, .enter: event.isARepeat ? nil : .enter
        case .delete, .deleteForward: event.isARepeat ? nil : .remove
        default: event.charactersIgnoringModifiers == "\u{1b}" ? .escape : nil
        }
    }
}

extension RuleDraft.MoveStep {
    var key: NSEvent.SpecialKey {
        switch self {
        case .up: .upArrow
        case .down: .downArrow
        case .outOfGroup: .leftArrow
        case .intoGroupAbove: .rightArrow
        }
    }
}

/// Puts a `RuleListView` behind the rows.
struct RuleListKeys: NSViewRepresentable {
    let spoken: String
    let focus: RuleFocus
    let onKey: (RuleListView.Key) -> Void
    /// What VoiceOver offers for the chosen row.
    let actions: () -> [RuleAction]
    let onFocus: (Bool) -> Void

    func makeNSView(context: Context) -> RuleListView {
        let view = RuleListView()
        view.setAccessibilityElement(true)
        view.setAccessibilityRole(.list)
        view.setAccessibilityLabel(EditorText.listName)
        focus.list = view
        return view
    }

    func updateNSView(_ view: RuleListView, context: Context) {
        view.onKey = onKey
        view.actions = actions
        // A moment later, because the keyboard can change hands while SwiftUI updates its views.
        view.onFocus = { [onFocus] hasKeyboard in Task { onFocus(hasKeyboard) } }
        view.setAccessibilityValue(spoken)
    }
}

/// Where a control is, so that the keyboard finds it.
struct RulePlace {
    /// Left of the first control.
    static let handleColumn = -1

    let focus: RuleFocus
    let row: Int
    let column: Int
}

/// A menu of the editor: what kind of rule it is, how it is meant, or its value.
struct RuleMenu: NSViewRepresentable {
    struct Choice {
        let title: String
        var image: NSImage?
        /// The heading above it, which stands there once for all that follow each other.
        var group: String?
    }

    let label: String
    let choices: [Choice]
    /// Nil if none of them is chosen.
    let chosen: Int?
    let place: RulePlace
    let onChoose: (Int) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSPopUpButton {
        let button = RulePopUpButton(frame: .zero, pullsDown: false)
        button.focus = place.focus
        button.target = context.coordinator
        button.action = #selector(Coordinator.choose)
        // A long title is cut off instead of making the row wider.
        button.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        button.cell?.lineBreakMode = .byTruncatingTail
        return button
    }

    func updateNSView(_ button: NSPopUpButton, context: Context) {
        context.coordinator.onChoose = onChoose
        place.focus.register(button, row: place.row, column: place.column)
        button.setAccessibilityLabel(label)
        let titles = choices.map(\.title)
        if context.coordinator.titles != titles {
            context.coordinator.titles = titles
            button.removeAllItems()
            var group: String?
            for (index, choice) in choices.enumerated() {
                if let next = choice.group, next != group {
                    group = next
                    let heading = NSMenuItem.sectionHeader(title: next)
                    heading.tag = -1
                    button.menu?.addItem(heading)
                }
                // Not `addItem(withTitle:)`, which removes an item with the same title.
                let item = NSMenuItem(title: choice.title, action: nil, keyEquivalent: "")
                item.image = choice.image
                // Its place in the menu would count the headings too.
                item.tag = index
                button.menu?.addItem(item)
            }
        }
        if button.selectedItem?.tag != chosen {
            button.selectItem(at: chosen.map { button.indexOfItem(withTag: $0) } ?? -1)
        }
    }

    @MainActor
    final class Coordinator: NSObject {
        var onChoose: (Int) -> Void = { _ in }
        var titles: [String] = []

        @objc func choose(_ button: NSPopUpButton) { onChoose(button.selectedTag()) }
    }
}

/// A menu that gets the keyboard and gives it on.
final class RulePopUpButton: NSPopUpButton {
    weak var focus: RuleFocus?

    // Otherwise it depends on Keyboard Navigation in System Settings.
    override var acceptsFirstResponder: Bool { isEnabled }

    override func keyDown(with event: NSEvent) {
        if focus?.handle(event, from: self) != true { super.keyDown(with: event) }
    }
}

/// A button of the editor: a title, a symbol, or a check box.
struct RuleButton: NSViewRepresentable {
    enum Look: Equatable {
        case title(String)
        case symbol(String)
        case checkBox(String, isOn: Bool)
    }

    let label: String
    let look: Look
    var help = ""
    let place: RulePlace
    let action: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSButton {
        let button = PushButton()
        button.focus = place.focus
        button.target = context.coordinator
        button.action = #selector(Coordinator.press)
        switch look {
        case .title:
            button.bezelStyle = .push
            button.cell?.lineBreakMode = .byTruncatingHead
            button.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        case .symbol(let name):
            button.isBordered = false
            button.imagePosition = .imageOnly
            button.image = NSImage(systemSymbolName: name, accessibilityDescription: label)
        case .checkBox: button.setButtonType(.switch)
        }
        return button
    }

    func updateNSView(_ button: NSButton, context: Context) {
        context.coordinator.action = action
        place.focus.register(button, row: place.row, column: place.column)
        switch look {
        case .title(let title): button.title = title
        case .symbol: break
        case .checkBox(let title, let isOn):
            button.title = title
            button.state = isOn ? .on : .off
        }
        button.toolTip = help.isEmpty ? nil : help
        button.setAccessibilityLabel(label)
    }

    @MainActor
    final class Coordinator: NSObject {
        var action: () -> Void = {}

        @objc func press() { action() }
    }

    private final class PushButton: NSButton {
        weak var focus: RuleFocus?

        /// SwiftUI turns the button on and off by itself, with every `.disabled` on it and around it.
        /// When that happens, only the button knows whether it had the keyboard.
        override var isEnabled: Bool {
            willSet {
                if isEnabled, !newValue, window?.firstResponder === self {
                    Task { [focus] in focus?.returnToList() }
                }
            }
        }

        override var acceptsFirstResponder: Bool { isEnabled }

        override func keyDown(with event: NSEvent) {
            if focus?.handle(event, from: self) != true { super.keyDown(with: event) }
        }
    }
}

/// A day. It shows and returns the day that `CaptureDay` counts, whatever the Mac's time zone is.
struct RuleDatePicker: NSViewRepresentable {
    let label: String
    let day: CaptureDay
    let place: RulePlace
    let onChange: (CaptureDay) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSDatePicker {
        let picker = Picker()
        picker.focus = place.focus
        picker.datePickerStyle = .textFieldAndStepper
        picker.datePickerElements = .yearMonthDay
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        picker.calendar = calendar
        picker.timeZone = .gmt
        picker.target = context.coordinator
        picker.action = #selector(Coordinator.change)
        return picker
    }

    func updateNSView(_ picker: NSDatePicker, context: Context) {
        context.coordinator.onChange = onChange
        place.focus.register(picker, row: place.row, column: place.column)
        // SwiftUI can use the same view for the first day and for the only one.
        picker.setAccessibilityLabel(label)
        if CaptureDay(picker.dateValue) != day { picker.dateValue = day.date }
    }

    @MainActor
    final class Coordinator: NSObject {
        var onChange: (CaptureDay) -> Void = { _ in }

        @objc func change(_ picker: NSDatePicker) { onChange(CaptureDay(picker.dateValue)) }
    }

    private final class Picker: NSDatePicker {
        weak var focus: RuleFocus?

        override func keyDown(with event: NSEvent) {
            if focus?.handle(event, from: self) != true { super.keyDown(with: event) }
        }
    }
}

/// What is typed for a rule: a text in the path, or a number.
struct RuleTextField: NSViewRepresentable {
    let label: String
    let text: String
    let place: RulePlace
    let onChange: (String) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSTextField {
        let field = NSTextField()
        field.delegate = context.coordinator
        field.usesSingleLineMode = true
        field.cell?.isScrollable = true
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return field
    }

    func updateNSView(_ field: NSTextField, context: Context) {
        context.coordinator.view = self
        place.focus.register(field, row: place.row, column: place.column)
        // SwiftUI can use the same view for the first number and for the only one.
        field.setAccessibilityLabel(label)
        if field.stringValue != text { field.stringValue = text }
    }

    @MainActor
    final class Coordinator: NSObject, NSTextFieldDelegate {
        var view: RuleTextField

        init(_ view: RuleTextField) { self.view = view }

        func controlTextDidChange(_ notification: Notification) {
            if let field = notification.object as? NSTextField { view.onChange(field.stringValue) }
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
            let focus = view.place.focus
            switch command {
            case #selector(NSResponder.insertTab(_:)): focus.step(from: control, forward: true)
            case #selector(NSResponder.insertBacktab(_:)): focus.step(from: control, forward: false)
            case #selector(NSResponder.insertNewline(_:)), #selector(NSResponder.cancelOperation(_:)):
                focus.returnToList()
            default: return false
            }
            return true
        }
    }
}
