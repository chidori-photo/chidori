import SwiftUI
import ChidoriDomain

/// The names that exist twice in one folder, spelled in two ways, and what that
/// means. The user can only fix them on the NAS.
struct NameConflictsView: View {
    let conflicts: [NameConflict]

    // Lets the keyboard reach and read the pairs, as in `FailedFoldersView`.
    @State private var selection: NameConflict?
    // Grows with the text size.
    @ScaledMetric private var rowHeight: CGFloat = 28

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(LibrarySummaryText.nameConflictsText(count: conflicts.count))
                .font(.headline)
            Text("chidori uses the first name of each pair. Some files may not be reachable from this Mac. To fix a pair, rename or merge it on the NAS.")
                .font(.callout)
                .foregroundStyle(.secondary)
                // Wraps onto more lines instead of being cut off.
                .fixedSize(horizontal: false, vertical: true)
            // `\.self` identifies a row by the whole pair, because a folder and
            // a file can have the same path in the list.
            List(conflicts, id: \.self, selection: $selection) { conflict in
                HStack(spacing: 12) {
                    Text(conflict.path.displayPath)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer()
                    Text(LibrarySummaryText.otherNameText(conflict))
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .foregroundStyle(.secondary)
                }
                .font(.callout)
                .help(LibrarySummaryText.nameConflictLabel(conflict))
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(LibrarySummaryText.nameConflictLabel(conflict))
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            // A list has no height of its own, so show up to four rows.
            .frame(height: rowHeight * CGFloat(min(conflicts.count, 4)) + 8)
            .accessibilityLabel("Names in two spellings")
        }
        .frame(maxWidth: 560, alignment: .leading)
        .accessibilityElement(children: .contain)
    }
}

#if DEBUG
#Preview("Name conflicts") {
    NameConflictsView(conflicts: PreviewFixtures.nameConflicts())
        .padding(24)
}
#endif
