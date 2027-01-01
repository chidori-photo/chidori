import SwiftUI
import ChidoriDomain

/// The section of the right panel with all keywords: the tree that folders and collections have too, with a
/// checkbox for the selected photos in each row.
///
/// The keyboard stays in the field above the rows, so a click on a name only highlights the keyword that
/// the keys are about.
struct KeywordListSection: View {
    let model: AppModel

    private var highlighted: Binding<[Int64]> {
        Binding(
            get: { model.keywordList.highlighted.map { [$0] } ?? [] },
            set: { $0.first.map(model.clickOnKeyword) }
        )
    }

    var body: some View {
        let list = model.keywordList
        let isOpen = model.expandsKeywordList
        // What all checkboxes are about. The tree makes rows also while it scrolls, and SwiftUI doesn't notice
        // what they read then.
        _ = (list.boxMarks, list.marks, list.whyNoMarks, model.enablesPhotoChanges, model.whatIsOpening,
             list.rowsRevision)
        return OutlineTreeView(
            nodes: isOpen ? list.nodes : [],
            isNarrowed: list.isNarrowed,
            // The user sees what is typed, also after the arrow keys have gone far down.
            startsAgain: [AnyHashable(list.fieldRequest), AnyHashable(list.text)],
            counts: list.photoCounts,
            checkboxes: OutlineCheckboxes(checkbox: model.keywordCheckbox, startPress: model.startPress),
            toolTip: { id in list.row(of: id).map { KeywordText.tooltip(for: $0, count: list.photoCounts[id]) } },
            selection: highlighted,
            accessibilityLabel: "Keyword List",
            heading: AnyView(KeywordListHeading(model: model)),
            rowsFollowHeading: true,
            editor: isOpen ? list.renamedID.map { id in
                OutlineRowEditor(id: id, content: AnyView(KeywordNameField(model: model))) {
                    // Otherwise Return would no longer be about the name.
                    list.nameField.takeKeyboard()
                }
            } : nil,
            expandsOnlyKnown: true,
            menuItems: { $0.first.map { KeywordContextMenu(model: model, keywordID: $0).items } ?? [] },
            closingItems: { model.closingKeywords(clicked: $0).items },
            allowsSeveral: false,
            leavesKeyboard: true,
            revealed: list.revealed,
            memory: list.memory,
            hasBackground: true
        )
    }
}

/// What is above the rows and scrolls with them: the heading, the field, and why there are no keywords.
private struct KeywordListHeading: View {
    let model: AppModel

    var body: some View {
        // `@Bindable` makes bindings to the properties of an observable object.
        @Bindable var model = model
        VStack(alignment: .leading, spacing: 0) {
            SectionHeading(title: "Keyword List", isOpen: $model.expandsKeywordList)
            if model.expandsKeywordList {
                Group {
                    KeywordListField(model: model)
                        .frame(height: 32)
                    if let hint {
                        Text(hint)
                            .frame(maxWidth: .infinity, minHeight: 24, alignment: .leading)
                    }
                    if model.keywordList.couldNotRead, model.keywordList.tree == nil {
                        Button("Try Again") {
                            Task { await model.readKeywordTree() }
                        }
                        .accessibilityLabel("Try Again to Read All Keywords")
                    }
                }
                .padding(.horizontal, 16)
            }
        }
        // As much as the list of Keywording leaves free above its heading.
        .padding(.top, OutlinePresentationMetrics.spaceBelowRows)
        .font(.body)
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
        return list.nodes.isEmpty ? KeywordText.noneFound : nil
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
                onLeave: {}
            )
            if let problem = list.renameProblem {
                KeywordProblem(text: problem)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

extension AppModel {
    /// The checkbox of a keyword: checked if all of the photos have it, a dash if some do, a dot if they
    /// only have one inside it.
    func keywordCheckbox(of keywordID: Int64) -> OutlineCheckbox {
        let list = keywordList
        // Read for every box, or SwiftUI wouldn't learn that all of them are off now.
        let (isOn, whyOff) = (enablesKeywordBox(keywordID), whyKeywordMarkIsOff(keywordID))
        let row = list.row(of: keywordID)
        let mark: OutlineCheckbox.Mark? = switch list.boxMarks?.mark(of: keywordID) {
        case .onAll: .on
        case .onSome: .mixed
        case .onlyInside: .dot
        case .onNone: .off
        case nil: nil
        }
        return OutlineCheckbox(
            mark: mark,
            isEnabled: isOn,
            label: row.map(list.boxLabel) ?? "",
            unknownMark: KeywordText.notKnown,
            // Voice Control has to find it without the numbers.
            spokenNames: row.map { [$0.name, $0.path] } ?? [],
            help: (isOn ? row.flatMap { list.boxMarks?.help(for: $0) } : whyOff) ?? "")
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
