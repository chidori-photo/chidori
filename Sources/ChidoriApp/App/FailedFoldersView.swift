import SwiftUI
import ChidoriDomain

/// The folders that couldn't be read, and why. The status bar offers to try
/// them again.
struct FailedFoldersView: View {
    let folders: [Folder]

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
        }
        .frame(maxWidth: 560, alignment: .leading)
        .accessibilityElement(children: .contain)
    }
}

#if DEBUG
#Preview("Failed folders") {
    FailedFoldersView(folders: PreviewFixtures.failedFolders())
        .padding(24)
}
#endif
