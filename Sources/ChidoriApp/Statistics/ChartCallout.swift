import SwiftUI

/// The small box in a chart with the numbers of what is under the pointer.
///
/// It stands beside that, on the side with more room, so that it never leaves the chart. As wide
/// as the plot itself, so that it can be laid over it.
struct ChartCallout: View {
    let title: String
    let detail: String
    /// From where to where the marked part goes, in the plot.
    let marked: ClosedRange<CGFloat>
    let plotWidth: CGFloat

    var body: some View {
        let isOnTheRight = marked.lowerBound + marked.upperBound < plotWidth
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
            Text(detail)
        }
        .font(.role(.small))
        .monospacedDigit()
        .fixedSize()
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(Color(nsColor: .windowBackgroundColor))
        .border(StatisticsColor.mark)
        .padding(.leading, isOnTheRight ? marked.upperBound + 6 : 0)
        .padding(.trailing, isOnTheRight ? 0 : plotWidth - marked.lowerBound + 6)
        .frame(width: plotWidth, alignment: isOnTheRight ? .leading : .trailing)
    }
}
