import SwiftUI
import ChidoriDomain

/// The window with all keys of chidori: a search field, and below it the keys in groups.
public struct KeyListView: View {
    /// What `openWindow` finds the window by.
    public static let windowID = "keyboard-shortcuts"
    public static let title = KeyListButton.title

    private let model: AppModel?
    private let previewLabels: ColorLabelText
    @State private var search: String

    /// - Parameter model: It knows the user's names for the color labels.
    public init(model: AppModel) {
        self.model = model
        previewLabels = .colors
        _search = State(initialValue: "")
    }

    /// For previews and tests.
    init(labels: ColorLabelText, search: String = "") {
        model = nil
        previewLabels = labels
        _search = State(initialValue: search)
    }

    public var body: some View {
        let groups = KeyList.groups(labels: model?.labelText ?? previewLabels).matching(search)
        VStack(spacing: 0) {
            SearchField(prompt: "Search for an action or a key", text: $search, takesKeyboard: true)
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    ForEach(groups, content: KeyListGroup.init)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(16)
            }
            // Another search is another list, which begins at its top.
            .id(search)
            .overlay {
                if groups.isEmpty {
                    Text("No shortcuts found.")
                        .font(.role(.explanation))
                }
            }
        }
        .frame(minWidth: 360, minHeight: 280)
    }
}

private struct KeyListGroup: View {
    let group: KeyList.Group

    init(_ group: KeyList.Group) { self.group = group }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(group.name)
                .font(.role(.heading))
            ForEach(group.rows) { row in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    if let label = row.label {
                        // As in menus, but SwiftUI puts a symbol of its own at the height of the text.
                        Image(systemName: "circle.fill")
                            .imageScale(.small)
                            .foregroundStyle(Color(nsColor: label.nsColor))
                            .accessibilityHidden(true)
                    }
                    Text(row.action)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 18)
                    // The action wraps, and the keys don't.
                    Text(row.keyText)
                        .fixedSize()
                }
            }
            if let note = group.note {
                Text(note)
                    .font(.role(.explanation))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

#if DEBUG
#Preview("All keys") {
    KeyListView(labels: PreviewFixtures.ownLabelText).frame(width: 480, height: 640)
}

#Preview("A search") {
    KeyListView(labels: PreviewFixtures.ownLabelText, search: "label").frame(width: 480, height: 640)
}

#Preview("Nothing found") {
    KeyListView(labels: .colors, search: "Meadow").frame(width: 360, height: 280)
}
#endif
