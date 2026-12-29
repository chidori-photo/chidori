import SwiftUI
import ChidoriDomain

/// The section of the right panel with all keywords.
struct KeywordListSection: View {
    static let fieldID = "keywordListField"

    let model: AppModel

    var body: some View {
        KeywordListField(model: model)
            .id(Self.fieldID)
        if let hint {
            Text(hint)
                .lineLimit(nil)
        }
        if model.keywordList.couldNotRead, model.keywordList.tree == nil {
            Button("Try Again") {
                Task { await model.readKeywordTree() }
            }
            .accessibilityLabel("Try Again to Read All Keywords")
        }
        // The list only makes views for the rows in view.
        ForEach(model.keywordList.rows) { row in
            KeywordListRowView(model: model, row: row)
        }
    }

    /// Why there are no keywords.
    private var hint: String? {
        let list = model.keywordList
        guard let tree = list.tree else {
            return list.couldNotRead ? KeywordText.notRead : nil
        }
        guard !tree.keywords.isEmpty else {
            return KeywordText.noneExist
        }
        return list.rows.isEmpty ? KeywordText.noneFound : nil
    }
}

/// A view of its own, so that typing doesn't redraw the rest.
private struct KeywordListField: View {
    let model: AppModel

    var body: some View {
        let list = model.keywordList
        KeywordTextField(
            text: list.text,
            label: KeywordText.listFieldName,
            help: KeywordText.listFieldHelp(offersFilter: model.enablesFilter),
            focus: list.field,
            isSearch: true,
            onChange: { list.text = $0 },
            onMove: { model.moveInKeywordList(forward: $0) },
            onStep: { model.stepInKeywordList(into: $0) },
            onReturn: {
                // Holding the key down would add and remove it in turn.
                if !NSApplication.shared.isKeyHeldDown, !list.isAsking {
                    // A key does it at once, so the press ends where it starts.
                    list.highlighted.map { model.startPress(on: $0)() }
                }
            },
            onOptionReturn: {
                if !NSApplication.shared.isKeyHeldDown {
                    list.highlighted.map(model.filterByKeyword)
                }
            },
            onDelete: { false },
            onCommandDelete: {
                list.highlighted.map(model.askToDeleteKeyword) != nil
            },
            onEscape: {
                model.leaveKeywordList()
                list.field.show(list.text)
            },
            // Without the keyboard, no key would be about it.
            onLeave: { list.highlighted = nil }
        )
    }
}

/// One keyword: whether it is open, a checkbox for the selected photos, its name, and how many
/// of all photos have it.
///
/// The box, and the name with the number, are views of their own. SwiftUI updates only the views
/// that read what has changed: selecting another photo changes nothing but the boxes, and
/// counting nothing but the numbers and what VoiceOver reads for the boxes.
private struct KeywordListRowView: View {
    let model: AppModel
    let row: KeywordListRow

    var body: some View {
        let isHighlighted = model.keywordList.highlighted == row.keywordID
        let sideways = model.keywordList.sideways
        HStack(alignment: .firstTextBaseline, spacing: KeywordListSideways.Metrics.gap) {
            triangle
                .frame(width: KeywordListSideways.Metrics.triangle)
                .keywordTriangleSideways(sideways, depth: row.depth)
            KeywordBox(model: model, row: row, isHighlighted: isHighlighted)
            if model.keywordList.renamedID == row.keywordID {
                KeywordNameField(model: model)
            } else {
                KeywordNameAndCount(model: model, row: row, isHighlighted: isHighlighted)
            }
        }
        .keywordIndentation(sideways, depth: row.depth)
        .keywordRow(isHighlighted: isHighlighted, verticalPadding: 0)
        // The list's rows are 4 points higher than this, and none of them is without effect.
        .contentShape(.rect.inset(by: -2))
        // The triangle and the box take their own clicks. Without the mouse, the arrow keys do the same.
        .onTapGesture { model.clickOnKeyword(row.keywordID) }
        .listRowInsets(EdgeInsets())
        .keywordContextMenu(model: model, keywordID: row.keywordID)
    }

    @ViewBuilder
    private var triangle: some View {
        if let isOpen = row.isOpen {
            Button {
                model.keywordList.setOpen(!isOpen, row.keywordID)
            } label: {
                Image(systemName: isOpen ? "chevron.down" : "chevron.right")
                    .frame(minWidth: 20, minHeight: 20)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .imageScale(.small)
            .accessibilityLabel("\(isOpen ? "Hide" : "Show") Keywords in \(row.path)")
        } else {
            // Text, so that it has a baseline to stand on.
            Text(verbatim: "")
        }
    }
}

/// The name of a keyword, and at the right how many photos in the library have it.
private struct KeywordNameAndCount: View {
    let model: AppModel
    let row: KeywordListRow
    let isHighlighted: Bool
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let count = model.keywordList.photoCounts[row.keywordID]
        // Reading it is what makes SwiftUI ask for the color again when it changes.
        _ = contrast
        return HStack(alignment: .firstTextBaseline, spacing: KeywordListSideways.Metrics.gapBeforeCount) {
            // Always on one line: a new number could give the name another one, and all rows
            // below would move. The tooltip has the whole name.
            Text(row.name)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
                .keywordNameSideways(model.keywordList.sideways, depth: row.depth)
            if let count {
                Text(count.formatted())
                    .font(Font(CountStyle.font))
                    .foregroundStyle(Color(nsColor: CountStyle.color(isHighlighted: isHighlighted)))
                    // The name makes room, never the number.
                    .fixedSize()
            }
        }
        // The box says both.
        .accessibilityHidden(true)
        .help(KeywordText.tooltip(for: row, count: count))
    }
}

/// The name of a keyword while it is edited, and below it why the keyword can't have it.
private struct KeywordNameField: View {
    let model: AppModel

    var body: some View {
        let list = model.keywordList
        VStack(alignment: .leading, spacing: 3) {
            KeywordTextField(
                text: list.newName,
                label: KeywordText.renameFieldName,
                help: KeywordText.renameHelp,
                focus: list.nameField,
                onChange: { list.newName = $0 },
                onMove: { _ in false },
                onReturn: { model.renameKeyword() },
                onDelete: { false },
                onEscape: { model.stopRenamingKeyword() },
                onLeave: { list.showWaitingTree() }
            )
            if let problem = list.renameProblem {
                KeywordProblem(text: problem)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Works out what the checkbox of a keyword shows.
///
/// It is apart from the box, because it runs for all rows in view each time that the user goes to
/// another photo. SwiftUI makes a view again only if one of its values is another one, and that
/// is so for few boxes. Making a checkbox takes much longer than this.
private struct KeywordBox: View {
    let model: AppModel
    let row: KeywordListRow
    let isHighlighted: Bool

    var body: some View {
        let list = model.keywordList
        let isOn = model.enablesKeywordBox(row.keywordID)
        KeywordCheckbox(
            model: model, row: row, mark: list.boxMarks?.mark(of: row.keywordID), isOn: isOn, isHighlighted: isHighlighted,
            label: list.boxLabel(of: row),
            help: (isOn ? list.boxMarks?.help(for: row) : model.whyKeywordMarkIsOff(row.keywordID)) ?? "")
    }
}

/// Whether the photos have a keyword, as a checkbox of macOS: checked if all have it, a dash if
/// some do, empty if none does. A click gives it to all of them, or takes it away if all have it.
///
/// macOS has no box for a keyword that only has another one inside it on the photos, so that one
/// has a dot in an empty box.
///
/// Its `body` reads nothing from the model, and no value is a closure, which SwiftUI can't compare.
private struct KeywordCheckbox: View {
    let model: AppModel
    let row: KeywordListRow
    /// Nil if it isn't known.
    let mark: KeywordMark?
    let isOn: Bool
    let isHighlighted: Bool
    let label: String
    let help: String

    var body: some View {
        // Blue is only for what is selected, so the box has the color of the text.
        let color = isHighlighted ? NSColor.alternateSelectedControlTextColor : .labelColor
        KeywordCheckboxButton(model: model, row: row, mark: mark, color: color, label: label, help: help)
            // More than macOS draws, so that clicks right beside the box count too.
            .frame(width: KeywordListSideways.Metrics.box, height: 20)
            .overlay {
                if isOn {
                    CheckboxOutline(color: Color(nsColor: color), hasDot: mark == .onlyInside)
                        .frame(width: 16, height: 16)
                }
            }
            .disabled(!isOn)
            // While it is off, a click on it would be one on the row otherwise.
            .contentShape(.rect)
            .onTapGesture {}
    }
}

/// AppKit's checkbox. SwiftUI's `Toggle` only says when a click is over, but what a click does
/// depends on what the user saw when it began.
private struct KeywordCheckboxButton: NSViewRepresentable {
    let model: AppModel
    let row: KeywordListRow
    let mark: KeywordMark?
    let color: NSColor
    let label: String
    let help: String

    func makeNSView(context: Context) -> PressedCheckbox { PressedCheckbox() }

    func updateNSView(_ button: PressedCheckbox, context: Context) {
        button.startPress = { [model, id = row.keywordID] in model.startPress(on: id) }
        button.shownState = switch mark {
        case .onAll: .on
        case .onSome: .mixed
        case .onlyInside, .onNone, nil: .off
        }
        // For a checked box and a dash. macOS chooses a check mark that is clear on it.
        button.bezelColor = color
        button.toolTip = help
        button.setAccessibilityLabel(label)
        // macOS has no state for that, and would call the box "unchecked".
        button.unknownState = mark == nil ? KeywordText.notKnown : nil
        // Voice Control has to find it without the numbers.
        button.setAccessibilityUserInputLabels([row.name, row.path])
    }
}

/// A checkbox that asks at the start of a press what its end will do. It never changes its state by
/// itself: that is what the photos have, and a click can be refused.
private final class PressedCheckbox: NSButton {
    /// Returns what the end of the press does.
    var startPress: () -> () -> Void = { {} }
    var shownState = StateValue.off {
        didSet { state = shownState }
    }
    /// What VoiceOver reads if nobody knows the state.
    var unknownState: String?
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
        endPress()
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
    /// the row around it.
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
        unknownState ?? (shownState == .mixed ? 2 : shownState.rawValue)
    }
}

/// Lies over a checkbox that can be clicked. macOS draws an empty one as a pale area without an
/// edge, with a contrast of only 1.2 to 1. One that is off stays like that, so the two differ.
private struct CheckboxOutline: View {
    let color: Color
    /// Whether the photos have a keyword inside this one.
    let hasDot: Bool

    var body: some View {
        RoundedRectangle(cornerRadius: 5)
            .strokeBorder(color, lineWidth: 1)
            .overlay {
                if hasDot {
                    Circle().fill(color).frame(width: 6, height: 6)
                }
            }
            .allowsHitTesting(false)
            // The name of the box says it.
            .accessibilityHidden(true)
    }
}

#if DEBUG
#Preview("Keyword List") {
    let model = PreviewFixtures.makeModel()
    model.expandsKeywording = false
    model.selectAllItems(activating: nil)
    return RightPanel(model: model)
        .frame(width: 240, height: 400)
}

#Preview("Numbers in the Keyword List") {
    let model = PreviewFixtures.makeModel()
    model.expandsKeywording = false
    model.keywordTree = try? model.environment?.photoKeywords.all()
    for (number, keyword) in (model.keywordTree?.keywords ?? []).enumerated() {
        model.keywordList.setOpen(true, keyword.id)
        model.keywordList.photoCounts[keyword.id] = [1_234_567, 0, 348_141][number % 3]
    }
    return RightPanel(model: model)
        .frame(width: 240, height: 400)
}

/// Scroll sideways to read the long names.
#Preview("Keyword List: many levels") {
    let model = PreviewFixtures.makeModel()
    model.expandsKeywording = false
    let names = ["Places", "Europe and the Mediterranean", "Italy", "Lazio", "Rome and its surroundings", "Trastevere"]
    model.keywordTree = try? KeywordTree((0..<9).map { level in
        Keyword(
            id: Int64(level + 1), parentID: level == 0 ? nil : Int64(level), name: try KeywordName(names[level % names.count]))
    })
    for (number, keyword) in (model.keywordTree?.keywords ?? []).enumerated() {
        model.keywordList.setOpen(true, keyword.id)
        model.keywordList.photoCounts[keyword.id] = 3_482_141 >> (2 * (number % 10))
    }
    return RightPanel(model: model)
        .frame(width: 240, height: 400)
}

#Preview("Renaming a keyword") {
    let model = PreviewFixtures.makeModel()
    model.expandsKeywording = false
    model.keywordTree = try? model.environment?.photoKeywords.all()
    model.startRenamingKeyword(1)
    model.keywordList.newName = "Family"
    model.keywordList.renameProblem = KeywordText.renameProblem(CatalogError.keywordNameTaken(by: 3), inside: nil)
    return RightPanel(model: model)
        .frame(width: 240, height: 400)
}

#Preview("Keyword List, narrowed") {
    let model = PreviewFixtures.makeModel()
    model.expandsKeywording = false
    model.keywordTree = try? model.environment?.photoKeywords.all()
    model.keywordList.text = "rom"
    _ = model.moveInKeywordList(forward: true)
    return RightPanel(model: model)
        .frame(width: 240, height: 400)
}
#endif
