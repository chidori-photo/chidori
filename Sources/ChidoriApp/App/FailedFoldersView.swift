import SwiftUI
import ChidoriDomain

/// The folders that couldn't be read, and why. A message above the photos offers
/// to try them again.
struct FailedFoldersView: View {
    let folders: [Folder]
    var chance = IndexChance.now
    var canRetry = false
    let onShow: (Int64) -> Void
    var onRetry: (Int64) -> Void = { _ in }
    var onRetryAll: () -> Void = {}

    // A `List` with a selection can be reached with Tab and read with the arrow
    // keys. Return shows the selected folder.
    @State private var selection: Int64?
    // Grows with the text size.
    @ScaledMetric private var rowHeight: CGFloat = 28

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(LibrarySummaryText.failedFoldersText(count: folders.count))
                .font(.role(.heading))
            List(folders, id: \.id, selection: $selection) { folder in
                HStack(spacing: 12) {
                    Text(folder.path.displayPath)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer()
                    if let failure = folder.failure {
                        Text(LibrarySummaryText.failureText(failure))
                    }
                    Button("Show") {
                        onShow(folder.id)
                    }
                    .controlSize(.small)
                }
                .font(.role(.explanation))
                .help(folder.path.displayPath)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(LibrarySummaryText.failedFolderLabel(folder))
                // VoiceOver reads the row as one element, so it needs the button
                // as an action.
                .accessibilityAction(named: "Show") {
                    onShow(folder.id)
                }
            }
            // `primaryAction` is a double-click. The menu itself stays empty.
            .contextMenu(forSelectionType: Int64.self) { _ in
            } primaryAction: { ids in
                ids.first.map(onShow)
            }
            .onKeyPress(.return) {
                guard let selection else {
                    return .ignored
                }
                onShow(selection)
                return .handled
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            // A list has no height of its own, so show up to four rows.
            .frame(height: rowHeight * CGFloat(min(folders.count, 4)) + 8)
            .accessibilityLabel("Folders that couldn't be read")
        }
        .frame(maxWidth: 560, alignment: .leading)
        .accessibilityElement(children: .contain)
    }
}

#if DEBUG
#Preview("Failed folders") {
    FailedFoldersView(folders: PreviewFixtures.failedFolders(), onShow: { _ in })
        .padding(24)
}
#endif
