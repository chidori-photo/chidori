import SwiftUI
import ChidoriDomain

/// The folders that couldn't be read, why, and what can be done. There can be hundreds of them.
struct FailedFoldersView: View {
    let folders: [Folder]
    /// Without a chance to index now, one line says when, instead of a gray button in each row.
    let chance: IndexChance
    /// False also for a moment, such as while a folder is checked.
    let canRetry: Bool
    let onShow: (Int64) -> Void
    let onRetry: (Int64) -> Void
    let onRetryAll: () -> Void

    // A `List` with a selection can be reached with Tab and read with the arrow
    // keys. Return shows the selected folder.
    @State private var selection: Int64?
    // Grows with the text size.
    @ScaledMetric private var rowHeight: CGFloat = 42

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(LibrarySummaryText.failedFoldersText(count: folders.count))
                    .fontWeight(.semibold)
                    .monospacedDigit()
                Spacer()
                if folders.count > 1, chance == .now {
                    Button(LibraryStatusControl.retryFailed.title, action: onRetryAll)
                        .controlSize(.small)
                        .disabled(!canRetry)
                }
            }
            if let wait = LibrarySummaryText.waitText("try again", chance) {
                Text(wait)
                    .fixedSize(horizontal: false, vertical: true)
            }
            // `List` makes rows only for what is in view.
            List(folders, id: \.id, selection: $selection) { folder in
                row(folder)
            }
            .contextMenu(forSelectionType: Int64.self) { ids in
                if let id = ids.first {
                    Button("Show Folder") { onShow(id) }
                    if chance == .now {
                        Button("Try Again") { onRetry(id) }
                            .disabled(!canRetry)
                    }
                }
            } primaryAction: { ids in
                // A double-click.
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
            // A list has no height of its own, so show up to five rows.
            .frame(height: rowHeight * CGFloat(min(folders.count, 5)) + 8)
            .accessibilityLabel("Folders that couldn't be read")
        }
        .font(.role(.explanation))
        .frame(maxWidth: 560, alignment: .leading)
        .accessibilityElement(children: .contain)
    }

    private func row(_ folder: Folder) -> some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(folder.path.displayPath)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if let failure = folder.failure {
                    Text(LibrarySummaryText.failureText(failure))
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            Button("Show Folder") { onShow(folder.id) }
            if chance == .now {
                Button("Try Again") { onRetry(folder.id) }
                    .disabled(!canRetry)
            }
        }
        .controlSize(.small)
        .frame(minHeight: rowHeight - 8)
        .help(folder.path.displayPath)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(LibrarySummaryText.failedFolderLabel(folder))
        // VoiceOver reads the row as one element, so it needs the buttons
        // as actions.
        .accessibilityActions {
            Button("Show Folder") { onShow(folder.id) }
            if chance == .now, canRetry {
                Button("Try Again") { onRetry(folder.id) }
            }
        }
    }
}

#if DEBUG
#Preview("Failed folders") {
    FailedFoldersView(
        folders: PreviewFixtures.failedFolders(), chance: .now, canRetry: true,
        onShow: { _ in }, onRetry: { _ in }, onRetryAll: {}
    )
    .padding(24)
}

#Preview("Failed folders while indexing runs") {
    FailedFoldersView(
        folders: PreviewFixtures.failedFolders(), chance: .afterIndexing, canRetry: false,
        onShow: { _ in }, onRetry: { _ in }, onRetryAll: {}
    )
    .padding(24)
}
#endif
