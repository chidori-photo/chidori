import Charts
import SwiftUI
import ChidoriDomain

/// The file sizes: mean, median and standard deviation, and a histogram.
struct FileSizeSection: View {
    let statistics: FileSizeStatistics

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("File sizes")
                .font(.role(.heading))
            if statistics.count == 0 {
                Text("No photos or videos to measure.")
                    .font(.role(.explanation))
            } else {
                HStack(alignment: .top, spacing: 40) {
                    measure("Median", StatisticsText.bytes(statistics.medianBytes))
                    measure("Mean", StatisticsText.bytes(statistics.meanBytes))
                    measure("Standard deviation", StatisticsText.bytes(statistics.standardDeviationBytes))
                }
                Text(StatisticsText.binExplanation(statistics))
                    .font(.role(.explanation))
                if statistics.emptyFileCount > 0 {
                    Text(StatisticsText.emptyFiles(statistics.emptyFileCount))
                        .font(.role(.explanation))
                }
                FileSizeChart(bins: statistics.bins)
                    .frame(height: 240)
                    .padding(.top, 8)
            }
        }
    }

    private func measure(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.role(.explanation))
            Text(value)
                .font(.role(.text))
                .monospacedDigit()
        }
    }
}

/// A histogram on a logarithmic scale: each bin goes from one mark of the axis to the next.
private struct FileSizeChart: View {
    let bins: [FileSizeBin]

    var body: some View {
        // Every bin begins where the one before ends, so the last one adds one more edge.
        let edges = bins.map(\.lowerBound) + bins.suffix(1).map(\.upperBound)
        Chart(bins) { bin in
            // Not a `BarMark`: that one is made for categories and leaves gaps between them, while
            // the bars of a histogram go from edge to edge.
            RectangleMark(
                xStart: .value("From", bin.index),
                xEnd: .value("To", bin.index + 1),
                yStart: .value("Files", 0),
                yEnd: .value("Files", bin.count)
            )
            .foregroundStyle(StatisticsColor.bar)
            RuleMark(x: .value("From", bin.index), yStart: .value("Files", 0), yEnd: .value("Files", bin.count))
                .foregroundStyle(Color(nsColor: .windowBackgroundColor))
                .lineStyle(StrokeStyle(lineWidth: 1))
        }
        .chartXScale(domain: 0...max(bins.count, 1))
        .chartXAxis {
            AxisMarks(preset: .aligned, values: Array(edges.indices)) { value in
                AxisTick(stroke: StrokeStyle(lineWidth: 1)).foregroundStyle(StatisticsColor.mark)
                AxisValueLabel(anchor: .top) {
                    if let index = value.as(Int.self), edges.indices.contains(index) {
                        Text(StatisticsText.binEdge(edges[index]))
                            .font(.role(.small)).monospacedDigit().foregroundStyle(Color.primary)
                    }
                }
            }
        }
        .chartYAxis {
            AxisMarks(position: .leading) { value in
                AxisGridLine().foregroundStyle(StatisticsColor.grid)
                AxisValueLabel {
                    if let count = value.as(Int.self) {
                        Text(StatisticsText.count(count))
                            .font(.role(.small)).monospacedDigit().foregroundStyle(Color.primary)
                    }
                }
            }
        }
        .chartYAxisLabel(position: .top, alignment: .leading) {
            Text("Photos and videos").font(.role(.small)).foregroundStyle(Color.primary)
        }
        // Half of the last label is beyond the axis.
        .padding(.trailing, 24)
    }
}
