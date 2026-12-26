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
            help: KeywordText.listFieldHelp,
            focus: list.field,
            isSearch: true,
            onChange: { list.text = $0 },
            onMove: { model.moveInKeywordList(forward: $0) },
            onStep: { model.stepInKeywordList(into: $0) },
            onReturn: {
                // Holding the key down would add and remove it in turn.
                if !NSApplication.shared.isKeyHeldDown, !list.isAsking {
                    list.highlighted.map(model.toggleKeyword)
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

/// One keyword: whether it is open, how many of the selected photos have it, its name, how many
/// of all photos have it, and the arrow that filters by it.
///
/// The mark, the name with the number, and the arrow are views of their own. SwiftUI updates only
/// the views that read what has changed: selecting another photo changes nothing but the marks,
/// and counting nothing but the numbers and what VoiceOver reads for the marks.
private struct KeywordListRowView: View {
    let model: AppModel
    let row: KeywordListRow

    var body: some View {
        let isHighlighted = model.keywordList.highlighted == row.keywordID
        HStack(alignment: .firstTextBaseline, spacing: 2) {
            triangle
                .frame(width: 14)
            KeywordMarkButton(model: model, row: row)
            if model.keywordList.renamedID == row.keywordID {
                KeywordNameField(model: model)
            } else {
                KeywordNameAndCount(model: model, row: row, isHighlighted: isHighlighted)
            }
            KeywordFilterButton(model: model, row: row)
        }
        .padding(.leading, CGFloat(row.depth) * OutlinePresentationMetrics.indentationPerLevel)
        .keywordRow(isHighlighted: isHighlighted, verticalPadding: 0)
        // The list's rows are 4 points higher than this, and none of them is without effect.
        .contentShape(.rect.inset(by: -2))
        // The buttons take their own clicks. Without the mouse, the arrow keys do the same.
        .onTapGesture { model.clickOnKeyword(row.keywordID) }
        .listRowInsets(EdgeInsets())
        .keywordContextMenu(model: model, keywordID: row.keywordID)
    }

    @ViewBuilder
    private var triangle: some View {
        if let isOpen = row.isOpen {
            KeywordRowButton(symbol: isOpen ? "chevron.down" : "chevron.right") {
                model.keywordList.setOpen(!isOpen, row.keywordID)
            }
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
        return HStack(alignment: .firstTextBaseline, spacing: 6) {
            // Always on one line: a new number could give the name another one, and all rows
            // below would move. The tooltip has the whole name, and `HighlightedKeywordName` too.
            Text(row.name)
                .lineLimit(1)
                // Names of trips and series often differ only at the end.
                .truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let count {
                Text(count.formatted())
                    .font(Font(CountStyle.font))
                    .foregroundStyle(Color(nsColor: CountStyle.color(isHighlighted: isHighlighted)))
                    // The name makes room, never the number.
                    .fixedSize()
            }
        }
        // The mark says both.
        .accessibilityHidden(true)
        .help(KeywordText.tooltip(for: row, count: count))
    }
}

/// The whole name of the highlighted keyword, below the list. In its row it can be cut off, and
/// without the mouse there is no tooltip.
///
/// It has room for two lines even while it is empty, so that the list keeps its size and no row
/// moves. A longer name takes more, and the list scrolls if its row would be covered.
struct HighlightedKeywordName: View {
    let model: AppModel

    var body: some View {
        ZStack(alignment: .topLeading) {
            // `lineLimit` doesn't keep the room while the text is empty.
            Text(verbatim: "\n").hidden()
            Text(model.keywordList.highlightedRow?.name ?? "")
        }
        // Never fewer lines than the name needs.
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
        .background(PanelMaterial())
        .onGeometryChange(for: CGFloat.self, of: \.size.height) { _ in
            // A moment later, because the list gets its new height only after this.
            Task { model.keywordList.highlightRequest += 1 }
        }
        // VoiceOver reads the row.
        .accessibilityHidden(true)
    }
}

/// The background that a sidebar's list has, for what stands below one. SwiftUI's materials have
/// another color, so this asks AppKit for it.
private struct PanelMaterial: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .sidebar
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {}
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

private struct KeywordMarkButton: View {
    let model: AppModel
    let row: KeywordListRow

    var body: some View {
        let marks = model.keywordList.marks
        KeywordRowButton(symbol: marks?.mark(of: row.keywordID).symbol) {
            model.toggleKeyword(row.keywordID)
        }
        .disabled(!model.enablesKeywordMark(row.keywordID))
        // Takes the click while the button is off, as below. Otherwise it would be one on the row.
        .onTapGesture {}
        .help(marks?.help(for: row) ?? KeywordMarks.help(for: row))
        // SwiftUI tells VoiceOver neither the level of a row nor that it is open. The path
        // stands for the first, and the value says the second.
        .accessibilityLabel(row.path)
        .accessibilityValue(model.keywordList.spokenState(of: row))
    }
}

private struct KeywordFilterButton: View {
    let model: AppModel
    let row: KeywordListRow

    var body: some View {
        let isOn = model.filtering.chosen.keywordIDs.contains(row.keywordID)
        KeywordRowButton(symbol: isOn ? "arrow.right.circle.fill" : "arrow.right") {
            model.filterByKeyword(row.keywordID)
        }
        .disabled(model.hasLeftFolder)
        .onTapGesture {}
        .imageScale(isOn ? .medium : .small)
        .help("Show only photos with \(row.path) (Option-Return)")
        .accessibilityLabel("Filter by \(row.path)")
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

private struct KeywordRowButton: View {
    /// Without a symbol, it keeps its room.
    let symbol: String?
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol ?? "square")
                .opacity(symbol == nil ? 0 : 1)
                .frame(minWidth: 20, minHeight: 20)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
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

#Preview("The whole name of the highlighted keyword") {
    let model = PreviewFixtures.makeModel()
    model.expandsKeywording = false
    model.keywordTree = try? KeywordTree([
        Keyword(id: 1, parentID: nil, name: KeywordName("2024-08-17 Summer holidays with the whole family")),
    ])
    model.keywordList.photoCounts = [1: 1_234_567]
    model.keywordList.highlighted = 1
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
