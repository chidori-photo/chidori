import Charts
import SwiftUI
import ChidoriDomain

/// The file sizes of the photos or of the videos: median, 90% and 99%, and a histogram.
struct FileSizeSection: View {
    let kind: StatisticsText.FileKind
    let statistics: FileSizeStatistics

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(StatisticsText.fileSizes(of: kind))
                .font(.role(.heading))
            if statistics.count == 0 {
                Text(StatisticsText.noFileSizes(of: kind))
                    .font(.role(.explanation))
            } else {
                HStack(alignment: .top, spacing: 24) {
                    measure("Median", StatisticsText.bytes(statistics.medianBytes))
                    measure("90% are up to", StatisticsText.bytes(statistics.ninetyPercentBytes))
                    measure("99% are up to", StatisticsText.bytes(statistics.ninetyNinePercentBytes))
                }
                if statistics.emptyFileCount > 0 {
                    Text(StatisticsText.emptyFiles(statistics.emptyFileCount))
                        .font(.role(.explanation))
                }
                if !statistics.bins.isEmpty {
                    Text(StatisticsText.binExplanation(statistics))
                        .font(.role(.explanation))
                    FileSizeChart(kind: kind, statistics: statistics)
                        .frame(height: 240)
                        .padding(.top, 8)
                }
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
        // So that the numbers of photos and videos are below each other.
        .frame(minWidth: 100, alignment: .leading)
    }
}

/// A histogram on a logarithmic scale: each bin goes from one mark of the axis to the next.
private struct FileSizeChart: View {
    let kind: StatisticsText.FileKind
    let statistics: FileSizeStatistics

    var body: some View {
        let bins = statistics.bins
        // Every bin begins where the one before ends, so the last one adds one more edge.
        let edges = bins.map(\.lowerBound) + bins.suffix(1).map(\.upperBound)
        Chart {
            ForEach(bins) { bin in
                // Not a `BarMark`: that one is made for categories and leaves gaps between them,
                // while the bars of a histogram go from edge to edge.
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
            if let median = statistics.medianPosition {
                RuleMark(x: .value("Median", median))
                    .foregroundStyle(StatisticsColor.line)
                    .lineStyle(StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
                    .annotation(
                        position: .top, spacing: 2,
                        overflowResolution: .init(x: .fit(to: .chart), y: .disabled)
                    ) {
                        Text("Median").font(.role(.small))
                    }
            }
        }
        .chartXScale(domain: 0...bins.count)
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
            Text(kind == .photos ? "Photos" : "Videos").font(.role(.small)).foregroundStyle(Color.primary)
        }
        .chartOverlay { chart in
            BinUnderPointer(chart: chart, kind: kind, statistics: statistics)
        }
        // Half of the last label is beyond the axis.
        .padding(.trailing, 24)
    }
}

/// Makes the bar under the pointer stand out and shows its range, number and share beside it.
///
/// It is a view of its own above the chart, so that moving the pointer draws only this again and
/// not the whole chart.
private struct BinUnderPointer: View {
    let chart: ChartProxy
    let kind: StatisticsText.FileKind
    let statistics: FileSizeStatistics
    @State private var index: Int?

    var body: some View {
        GeometryReader { area in
            if let frame = chart.plotFrame {
                let plot = area[frame]
                Color.clear
                    .contentShape(Rectangle())
                    // The whole height counts, because the bars of a few files are hard to hit.
                    .onContinuousHover { phase in
                        if case .active(let place) = phase, plot.contains(place) {
                            index = Int((place.x - plot.minX) / plot.width * CGFloat(statistics.bins.count))
                        } else {
                            index = nil
                        }
                    }
                // New numbers can have fewer bars than the pointer was over.
                if let index, statistics.bins.indices.contains(index) {
                    mark(statistics.bins[index], in: plot.size)
                        .offset(x: plot.minX, y: plot.minY)
                        .allowsHitTesting(false)
                }
            }
        }
    }

    private func mark(_ bin: FileSizeBin, in plot: CGSize) -> some View {
        let width = plot.width / CGFloat(statistics.bins.count)
        let left = width * CGFloat(bin.index)
        let top = chart.position(forY: bin.count) ?? plot.height
        // On the side with more room, so that it never leaves the chart.
        let isOnTheRight = bin.index < statistics.bins.count / 2
        return ZStack(alignment: .topLeading) {
            Rectangle()
                .fill(.primary.opacity(0.07))
                .frame(width: width, height: plot.height)
                .offset(x: left)
            Rectangle()
                .fill(.primary.opacity(0.3))
                .frame(width: width, height: max(plot.height - top, 0))
                .offset(x: left, y: top)
            VStack(alignment: .leading, spacing: 2) {
                Text(StatisticsText.binRange(bin))
                Text(StatisticsText.binCount(bin, of: statistics.count, kind))
            }
            .font(.role(.small))
            .monospacedDigit()
            .fixedSize()
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(Color(nsColor: .windowBackgroundColor))
            .border(StatisticsColor.mark)
            .padding(.leading, isOnTheRight ? left + width + 6 : 0)
            .padding(.trailing, isOnTheRight ? 0 : plot.width - left + 6)
            .frame(width: plot.width, alignment: isOnTheRight ? .leading : .trailing)
        }
        .frame(width: plot.width, height: plot.height, alignment: .topLeading)
    }
}
