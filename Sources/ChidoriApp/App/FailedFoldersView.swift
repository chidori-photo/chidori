import SwiftUI
import ChidoriDomain

/// The folders that couldn't be read, why, and a way to try them again.
struct FailedFoldersView: View {
    let folders: [Folder]
    /// Tries the folders again, or nil while an index job is active: only one
    /// job can be, and resuming it leaves these folders out.
    let retry: (() -> Void)?
    let isRetryDisabled: Bool

    // A `List` with a selection can be reached with Tab and read with the arrow
    // keys. The selection does nothing else.
    @State private var selection: Int64?
    // Grows with the text size.
    @ScaledMetric private var rowHeight: CGFloat = 28

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(LibrarySummaryText.failedFoldersText(count: folders.count))
                .font(.headline)
            List(folders, id: \.id, selection: $selection) { folder in
                HStack(spacing: 12) {
                    Text(folder.path.displayPath)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer()
                    if let failure = folder.failure {
                        Text(LibrarySummaryText.failureText(failure))
                            .foregroundStyle(.secondary)
                    }
                }
                .font(.callout)
                .help(folder.path.displayPath)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(LibrarySummaryText.failedFolderLabel(folder))
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            // A list has no height of its own, so show up to four rows.
            .frame(height: rowHeight * CGFloat(min(folders.count, 4)) + 8)
            .accessibilityLabel("Folders that couldn't be read")
            if let retry {
                Button("Retry Failed Folders", action: retry)
                    .controlSize(.large)
                    .disabled(isRetryDisabled)
                    .keyboardShortcut("r", modifiers: .command)
                    .help("Try to index these folders again (⌘R)")
                    .accessibilityLabel("Retry Failed Folders")
                    .accessibilityHint("Indexes the folders that couldn't be read, and their subfolders.")
            }
        }
        .frame(maxWidth: 560, alignment: .leading)
        .accessibilityElement(children: .contain)
    }
}

#if DEBUG
#Preview("Failed folders, retry offered") {
    FailedFoldersView(
        folders: PreviewFixtures.failedFolders(),
        retry: {},
        isRetryDisabled: false
    )
    .padding(24)
}

#Preview("Failed folders while a job is active") {
    FailedFoldersView(
        folders: PreviewFixtures.failedFolders(),
        retry: nil,
        isRetryDisabled: false
    )
    .padding(24)
}
#endif
