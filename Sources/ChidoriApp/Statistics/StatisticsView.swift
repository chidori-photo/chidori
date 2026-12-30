import AppKit
import Charts
import SwiftUI
import ChidoriDomain
import ChidoriServices

/// The window of the statistics: totals, keyword and folder Pareto charts, and a file-size
/// histogram. It only reads the catalog, calculates while it is open, and stops when it closes.
public struct StatisticsView: View {
    /// What `openWindow` finds the window by.
    public static let windowID = "statistics"
    /// The name of the window, in the Window menu too.
    public static let title = "Statistics"

    private let model: AppModel
    private let showWindow: @MainActor () -> Void
    @State private var statistics = StatisticsModel()
    @State private var targetProblem: StatisticsTargetProblem?
    @State private var loadRequest = 0

    /// A new value starts a new read, and cancels the one before. Closing the window cancels it too.
    private struct LoadKey: Equatable {
        let availability: StatisticsAvailability
        let request: Int
    }

    public init(model: AppModel, showWindow: @escaping @MainActor () -> Void = {}) {
        self.model = model
        self.showWindow = showWindow
    }

    public var body: some View {
        VStack(spacing: 0) {
            if let targetProblem {
                HStack(spacing: 6) {
                    Image(systemName: MessageKind.problem.symbol)
                    Text(targetProblem.userMessage)
                    Spacer(minLength: 0)
                }
                .font(.role(.explanation))
                .padding(.horizontal, 24)
                .padding(.vertical, 8)
                Divider()
            }
            content
        }
        .frame(minWidth: 760, minHeight: 520)
        .task(id: LoadKey(availability: model.statisticsAvailability, request: loadRequest)) {
            await followLibrary()
        }
    }

    @ViewBuilder
    private var content: some View {
        switch model.statisticsAvailability {
        case .waitingForLibrary:
            note(StatisticsText.waitingForLibrary)
        case .noLibrary:
            note(StatisticsText.noLibrary)
        case .ready:
            switch statistics.phase {
            case .loading:
                VStack(spacing: 10) {
                    ProgressView()
                    Text(StatisticsText.loading)
                        .font(.role(.explanation))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .unreadable:
                note(StatisticsText.unreadable) {
                    Button(StatisticsText.tryAgain) { retry() }
                }
            case .ready(let report):
                StatisticsContentView(
                    report: report,
                    openFolder: { folderID in
                        targetProblem = model.showStatisticsFolder(folderID, showWindow: showWindow)
                    },
                    openKeyword: { keywordID in
                        targetProblem = model.showStatisticsKeyword(keywordID, showWindow: showWindow)
                    }
                )
            }
        }
    }

    private func note(_ text: String, @ViewBuilder button: () -> some View = { EmptyView() }) -> some View {
        VStack(spacing: 12) {
            Text(text)
            button()
        }
        .font(.role(.explanation))
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(24)
    }

    private func followLibrary() async {
        guard model.statisticsAvailability == .ready, let service = model.statisticsService else {
            return
        }
        await statistics.load { try await service.execute() }
    }

    private func retry() {
        loadRequest += 1
    }
}

/// The loaded statistics, without the window's loading and error states. Also for previews.
struct StatisticsContentView: View {
    let report: StatisticsReport
    let openFolder: (Int64) -> Void
    let openKeyword: (Int64) -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                totals
                Divider()
                ParetoSection(
                    title: "Keywords by photos",
                    summary: StatisticsText.keywordSummary(report.keywords),
                    emptyText: "Add keywords to photos to see them here.",
                    series: report.keywords,
                    isKeyword: true,
                    open: openKeyword
                )
                Divider()
                ParetoSection(
                    title: "Folders by photos",
                    summary: StatisticsText.folderSummary(report.folders),
                    emptyText: "Index photos to see their folders here.",
                    series: report.folders,
                    isKeyword: false,
                    open: openFolder
                )
                Divider()
                FileSizeSection(statistics: report.fileSizes)
            }
            .padding(24)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var totals: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Library")
                .font(.role(.heading))
            HStack(alignment: .top, spacing: 56) {
                Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 16, verticalSpacing: 6) {
                    total("Photos", StatisticsText.count(report.totals.photos))
                    total("Videos", StatisticsText.count(report.totals.videos))
                    total("Size", StatisticsText.bytes(report.totals.sizeInBytes))
                }
                Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 16, verticalSpacing: 6) {
                    total("Folders", StatisticsText.count(report.totals.folders))
                    total("With a label, rating or keyword", StatisticsText.count(report.totals.annotated))
                }
            }
        }
    }

    private func total(_ label: String, _ value: String) -> some View {
        GridRow {
            Text(label)
                .font(.role(.explanation))
            Text(value)
                .font(.role(.text))
                .monospacedDigit()
        }
    }
}

private struct ParetoSection: View {
    let title: String
    let summary: String
    let emptyText: String
    let series: ParetoSeries
    let isKeyword: Bool
    let open: (Int64) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.role(.heading))
            Text(summary)
                .font(.role(.explanation))
                .monospacedDigit()
            if series.bars.isEmpty {
                Text(emptyText)
                    .font(.role(.explanation))
                    .padding(.vertical, 12)
            } else {
                ParetoChart(series: series, isKeyword: isKeyword, open: open)
                    .frame(height: CGFloat(series.bars.count) * 32 + 36)
            }
        }
    }
}

/// Horizontal bars in descending order, with the cumulative share as a line and the 80 % mark.
/// Clicking a bar opens that folder or keyword.
private struct ParetoChart: View {
    let series: ParetoSeries
    let isKeyword: Bool
    let open: (Int64) -> Void

    private var bars: [ParetoBar] { series.bars }
    private var labels: [String] { StatisticsText.chartLabels(bars, isKeyword: isKeyword) }
    /// Neutral tones that follow light and dark appearance. Charts otherwise draw marks in the
    /// accent color, which belongs to the primary action and selection.
    private static let barColor = Color(nsColor: .labelColor).opacity(0.24)
    private static let lineColor = Color(nsColor: .labelColor)
    private static let ruleColor = Color(nsColor: .labelColor).opacity(0.45)

    var body: some View {
        Chart {
            ForEach(Array(bars.enumerated()), id: \.element.id) { index, bar in
                let rank = Double(bars.count - index)
                BarMark(
                    x: .value("Share", bar.share * 100),
                    y: .value("Rank", rank)
                )
                .foregroundStyle(Self.barColor)
                .accessibilityLabel(Text(StatisticsText.barTooltip(bar)))
                .annotation(position: .trailing, alignment: .leading, spacing: 4) {
                    Text(StatisticsText.count(bar.count))
                        .font(.role(.small))
                        .monospacedDigit()
                }
                LineMark(
                    x: .value("Cumulative share", bar.cumulativeShare * 100),
                    y: .value("Rank", rank)
                )
                .foregroundStyle(Self.lineColor)
                .lineStyle(StrokeStyle(lineWidth: 1.5))
            }
            RuleMark(x: .value("80 percent", ParetoSeries.eightyPercent * 100))
                .foregroundStyle(Self.ruleColor)
                .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
                .annotation(position: .top, alignment: .trailing, spacing: 2) {
                    Text("80%")
                        .font(.role(.small))
                }
        }
        .chartXScale(domain: 0...115)
        .chartYScale(domain: 0.5...Double(bars.count) + 0.5)
        .chartXAxis {
            AxisMarks(values: [0, 20, 40, 60, 80, 100]) { value in
                AxisGridLine()
                AxisTick()
                AxisValueLabel {
                    if let percent = value.as(Int.self) {
                        Text("\(percent)%").monospacedDigit()
                    }
                }
            }
        }
        .chartYAxis {
            AxisMarks(position: .leading, values: bars.indices.map { Double(bars.count - $0) }) { value in
                AxisTick()
                AxisValueLabel {
                    if let rank = value.as(Double.self) {
                        let index = bars.count - Int(rank.rounded())
                        if bars.indices.contains(index) {
                            Text(labels[index])
                                .lineLimit(1)
                        }
                    }
                }
            }
        }
        .chartLegend(.hidden)
        .chartOverlay { proxy in
            GeometryReader { geometry in
                Rectangle()
                    .fill(.clear)
                    .contentShape(Rectangle())
                    .onTapGesture { location in
                        guard let plotFrame = proxy.plotFrame else { return }
                        let frame = geometry[plotFrame]
                        guard frame.contains(location) else { return }
                        let point = CGPoint(x: location.x - frame.minX, y: location.y - frame.minY)
                        guard let rank: Double = proxy.value(atY: point.y) else { return }
                        let index = bars.count - Int(rank.rounded())
                        guard bars.indices.contains(index) else { return }
                        open(bars[index].id)
                    }
            }
        }
    }
}

private struct FileSizeSection: View {
    let statistics: FileSizeStatistics

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("File sizes")
                .font(.role(.heading))
            if statistics.count == 0 {
                Text("No photos or videos to measure.")
                    .font(.role(.explanation))
            } else {
                Text("Each bar is a range four times as large as the one before it.")
                    .font(.role(.explanation))
                HStack(alignment: .top, spacing: 40) {
                    measure("Mean", StatisticsText.bytes(statistics.meanBytes))
                    measure("Median", StatisticsText.bytes(statistics.medianBytes))
                    measure("Standard deviation", StatisticsText.bytes(statistics.standardDeviationBytes))
                }
                if statistics.emptyFileCount > 0 {
                    Text("\(StatisticsText.count(statistics.emptyFileCount)) empty files are in the numbers but have no bar.")
                        .font(.role(.explanation))
                }
                FileSizeChart(statistics: statistics)
                    .frame(height: 220)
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

private struct FileSizeChart: View {
    let statistics: FileSizeStatistics

    private var bins: [FileSizeBin] { statistics.bins }

    var body: some View {
        Chart {
            ForEach(bins) { bin in
                BarMark(
                    x: .value("Range", Double(bin.index)),
                    y: .value("Files", bin.count),
                    width: .fixed(36)
                )
                .foregroundStyle(Color(nsColor: .labelColor).opacity(0.24))
            }
        }
        .chartXScale(domain: -0.5...(Double(max(bins.count - 1, 0)) + 0.5))
        .chartXAxis {
            AxisMarks(values: bins.map { Double($0.index) }) { value in
                AxisTick()
                AxisValueLabel {
                    if let index = value.as(Double.self).map({ Int($0.rounded()) }),
                       bins.indices.contains(index) {
                        Text(StatisticsText.bytes(bins[index].lowerBound))
                            .monospacedDigit()
                    }
                }
            }
        }
        .chartYAxis {
            AxisMarks(position: .leading) { value in
                AxisGridLine()
                AxisTick()
                AxisValueLabel {
                    if let count = value.as(Int.self) {
                        Text(count.formatted()).monospacedDigit()
                    }
                }
            }
        }
        .chartLegend(.hidden)
    }
}

#if DEBUG
#Preview("Statistics") {
    StatisticsContentView(
        report: PreviewFixtures.statisticsReport(),
        openFolder: { _ in },
        openKeyword: { _ in }
    )
    .frame(width: 1_040, height: 760)
}

#Preview("Statistics in dark appearance") {
    StatisticsContentView(
        report: PreviewFixtures.statisticsReport(),
        openFolder: { _ in },
        openKeyword: { _ in }
    )
    .frame(width: 1_040, height: 760)
    .preferredColorScheme(.dark)
}

#Preview("Statistics with no library") {
    StatisticsView(model: PreviewFixtures.makeNoRootModel())
        .frame(width: 1_040, height: 760)
}
#endif
