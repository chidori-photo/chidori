import SwiftUI
import ChidoriDomain

/// Every index action but the one that has a button in the toolbar, below the status in the details.
/// Resume Indexing is here too (`LibraryStatus.detailsRow`).
///
/// What starts something comes first. So the button that stops a check, which comes and goes, moves none
/// of them, and a second click on Check for Changes doesn't stop what the first one started.
struct LibraryActionButtons: View {
    let model: AppModel
    let status: LibraryStatus

    var body: some View {
        if !status.more.isEmpty {
            row(status.more.map { .start($0) })
        }
        if !status.detailsRow.isEmpty {
            row(status.detailsRow)
        }
    }

    private func row(_ controls: [LibraryStatusControl]) -> some View {
        WrappingRow(spacing: 8) {
            ForEach(controls, id: \.self) { control in
                LibraryStatusButton(model: model, control: control)
            }
        }
        .padding(.vertical, 4)
    }
}

/// A button for one index action.
struct LibraryStatusButton: View {
    let model: AppModel
    let control: LibraryStatusControl

    var body: some View {
        Button(control.title) {
            model.perform(control)
        }
        .disabled(!model.canPerform(control))
        .help(control.help ?? "")
        .accessibilityHint(control.accessibilityHint)
    }
}

/// Places views beside each other, and goes on below where the next one has no room, as text does.
/// An `HStack` would cut off their titles instead.
private struct WrappingRow: Layout {
    let spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        frames(width: proposal.width ?? .infinity, subviews).reduce(CGRect.zero) { $0.union($1) }.size
    }

    func placeSubviews(
        in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
    ) {
        // Not the width of `bounds`, which is only that of the widest line.
        for (subview, frame) in zip(subviews, frames(width: proposal.width ?? .infinity, subviews)) {
            subview.place(
                at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                proposal: ProposedViewSize(frame.size)
            )
        }
    }

    private func frames(width: CGFloat, _ subviews: Subviews) -> [CGRect] {
        var next = CGPoint.zero
        var lineHeight: CGFloat = 0
        return subviews.map { subview in
            let size = subview.sizeThatFits(.unspecified)
            if next.x > 0, next.x + size.width > width {
                next = CGPoint(x: 0, y: next.y + lineHeight + spacing)
                lineHeight = 0
            }
            defer {
                next.x += size.width + spacing
                lineHeight = max(lineHeight, size.height)
            }
            return CGRect(origin: next, size: size)
        }
    }
}

#if DEBUG
/// The most there can be: a job that chidori started by itself is paused.
#Preview("Index actions in the details") {
    let model = PreviewFixtures.makeNotIndexedModel(job: .interrupted, isAutomatic: true)
    VStack(alignment: .leading, spacing: 4) {
        if let status = model.libraryStatus {
            LibraryActionButtons(model: model, status: status)
        }
    }
    .padding(16)
    .frame(width: 560, alignment: .leading)
}
#endif
