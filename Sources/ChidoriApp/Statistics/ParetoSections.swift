import Charts
import SwiftUI
import ChidoriDomain

/// Neutral tones that follow light and dark appearance. Swift Charts otherwise draws in the
/// accent color, which belongs to the primary action and the selection.
enum StatisticsColor {
    static let bar = Color.primary.opacity(0.4)
    static let area = Color.primary.opacity(0.08)
    static let line = Color.primary
    static let mark = Color.primary.opacity(0.6)
    static let grid = Color.primary.opacity(0.12)
}

/// Where the parts of a row are: the name, the bar with its number, and beside the bars of the
/// keywords the cumulative share.
struct ParetoColumns {
    static let gap: CGFloat = 12
    /// Room for "1,234,567 · 12%" after the longest bar.
    static let number: CGFloat = 116

    let width: CGFloat

    init(width: CGFloat) {
        self.width = max(width, 600)
    }

    var name: CGFloat { min(width * 0.28, 300) }
    var cumulative: CGFloat { min(width * 0.32, 320) }

    /// How long the largest bar is.
    func longestBar(hasCumulative: Bool) -> CGFloat {
        width - name - Self.gap - Self.number - (hasCumulative ? cumulative + Self.gap : 0)
    }
}

/// A row of a chart: a name, its bar, and the number at the end of the bar. SwiftUI lays out the
/// three as one, so a bar can't be beside another name, as it could with the axis of a chart.
private struct ParetoRow: View {
    let name: String
    /// The folder above, in small text below the name.
    var above: String?
    /// Nil for the row of all others, which has only the number.
    let barWidth: CGFloat?
    let number: String
    let columns: ParetoColumns
    var lineLimit = 1

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .trailing, spacing: 0) {
                Text(name)
                    .font(.role(.text))
                    .lineLimit(lineLimit)
                if let above {
                    Text(above)
                        .font(.role(.small))
                        .lineLimit(1)
                }
            }
            .truncationMode(.middle)
            .multilineTextAlignment(.trailing)
            .frame(width: columns.name, alignment: .trailing)
            .padding(.trailing, ParetoColumns.gap)
            if let barWidth {
                Rectangle()
                    .fill(StatisticsColor.bar)
                    // A keyword with one photo still has a bar that can be seen.
                    .frame(width: max(barWidth, 1), height: 16)
                    .padding(.trailing, 6)
            }
            Text(number)
                .font(.role(.small))
                .monospacedDigit()
                .fixedSize()
            Spacer(minLength: 0)
        }
    }
}

/// The whole row is the button: it is pale gray under the pointer, which becomes a hand.
private struct ParetoRowStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        Row(configuration: configuration)
    }

    /// A view of its own, because only a view can remember where the pointer is.
    private struct Row: View {
        let configuration: Configuration
        @State private var isUnderPointer = false

        var body: some View {
            configuration.label
                .background(.primary.opacity(configuration.isPressed ? 0.14 : isUnderPointer ? 0.07 : 0))
                // Without this, only the text and the bar could be clicked.
                .contentShape(Rectangle())
                .onHover { isUnderPointer = $0 }
                .pointerStyle(.link)
        }
    }
}

/// The Pareto chart of the keywords: bars from the largest to the smallest, and beside them the
/// share that each has together with all above it.
///
/// The cumulative share has a place of its own beside the bars, not over them. Its axis goes to
/// 100%, while the bars are as long as they can be, so over each other the axis would be wrong
/// for the bars, and the line would go through their numbers.
struct KeywordSection: View {
    let series: ParetoSeries
    let columns: ParetoColumns
    let open: (Int64) -> Void

    private static let rowHeight: CGFloat = 24

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Keywords by photos")
                .font(.role(.title))
            if series.bars.isEmpty {
                Text("Add keywords to photos to see them here.")
                    .font(.role(.explanation))
            } else {
                Text(StatisticsText.keywordFinding(series))
                    .font(.role(.heading))
                Text(StatisticsText.keywordExplanation)
                    .font(.role(.explanation))
                VStack(alignment: .trailing, spacing: 0) {
                    CumulativeAxis()
                        .modifier(CumulativePlace(columns: columns))
                    rows
                        .background(alignment: .trailing) {
                            CumulativeGrid().modifier(CumulativePlace(columns: columns))
                        }
                        .overlay(alignment: .trailing) {
                            CumulativeLine(shares: shares)
                                .modifier(CumulativePlace(columns: columns))
                                .allowsHitTesting(false)
                        }
                }
                .padding(.top, 4)
            }
        }
    }

    private var rows: some View {
        let longest = columns.longestBar(hasCumulative: true)
        let names = StatisticsText.keywordLabels(series.bars)
        let largest = CGFloat(series.bars[0].count)
        return VStack(spacing: 0) {
            ForEach(Array(zip(series.bars, names)), id: \.0.id) { bar, name in
                Button { open(bar.id) } label: {
                    ParetoRow(
                        name: name, barWidth: longest * CGFloat(bar.count) / largest,
                        number: StatisticsText.countAndShare(bar.count, of: series.totalCount), columns: columns
                    )
                    .frame(width: columns.width, height: Self.rowHeight)
                }
                .buttonStyle(ParetoRowStyle())
                .help(StatisticsText.tooltip(bar))
            }
            if series.omittedCategoryCount > 0 {
                // No bar: it would be longer than the largest keyword's, and make all others short.
                ParetoRow(
                    name: StatisticsText.otherKeywords(series.omittedCategoryCount), barWidth: nil,
                    number: StatisticsText.countAndShare(series.omittedCount, of: series.totalCount), columns: columns
                )
                .frame(width: columns.width, height: Self.rowHeight)
            }
        }
    }

    /// One for each row, so that the line has its points at the height of the bars.
    private var shares: [Double] {
        series.bars.map(\.cumulativeShare) + (series.omittedCategoryCount > 0 ? [1] : [])
    }
}

/// Gives the axis, its lines and the curve the same width, with room on both sides for half a
/// label or dot.
private struct CumulativePlace: ViewModifier {
    let columns: ParetoColumns

    func body(content: Content) -> some View {
        content.padding(.horizontal, 16).frame(width: columns.cumulative)
    }
}

/// The marks of the axis of the cumulative share, as parts of its width.
private let cumulativeMarks: [Double] = [0, 0.5, ParetoSeries.eightyPercent, 1]

/// The axis above the cumulative share.
private struct CumulativeAxis: View {
    var body: some View {
        VStack(spacing: 2) {
            Text("Cumulative share")
                .font(.role(.small))
            GeometryReader { area in
                ForEach(cumulativeMarks, id: \.self) { mark in
                    Text(mark.formatted(.percent.precision(.fractionLength(0))))
                        .font(.role(.small))
                        .monospacedDigit()
                        .fixedSize()
                        // Without a width of its own, the label is in the middle of its line.
                        .frame(width: 0)
                        .offset(x: area.size.width * mark)
                }
            }
            .frame(height: 16)
        }
    }
}

/// The vertical lines of the axis behind the curve; the one at 80% is dashed.
private struct CumulativeGrid: View {
    var body: some View {
        GeometryReader { area in
            ForEach(cumulativeMarks, id: \.self) { mark in
                let isEightyPercent = mark == ParetoSeries.eightyPercent
                Path { path in
                    path.move(to: CGPoint(x: area.size.width * mark, y: 0))
                    path.addLine(to: CGPoint(x: area.size.width * mark, y: area.size.height))
                }
                .stroke(
                    isEightyPercent ? StatisticsColor.mark : StatisticsColor.grid,
                    style: StrokeStyle(lineWidth: 1, dash: isEightyPercent ? [4, 3] : []))
            }
        }
    }
}

/// The curve of the cumulative share, with a dot in the middle of each row.
private struct CumulativeLine: View {
    let shares: [Double]

    var body: some View {
        GeometryReader { area in
            let rowHeight = area.size.height / CGFloat(shares.count)
            let points = shares.enumerated().map { index, share in
                CGPoint(x: area.size.width * share, y: (CGFloat(index) + 0.5) * rowHeight)
            }
            Path { $0.addLines(points) }
                .stroke(StatisticsColor.line, lineWidth: 1.5)
            Path { path in
                for point in points {
                    path.addEllipse(in: CGRect(x: point.x - 2.5, y: point.y - 2.5, width: 5, height: 5))
                }
            }
            .fill(StatisticsColor.line)
        }
    }
}

/// How the photos are spread over the folders: the curve of all folders, and the largest ones.
///
/// With tens of thousands of folders, even the largest holds less than a hundredth of the photos.
/// Bars for the shares would all be slivers, and a cumulative line over twelve of them would stay
/// near 0%. So the curve goes over all folders, and the bars compare the largest with each other.
struct FolderSection: View {
    let series: ParetoSeries
    let columns: ParetoColumns
    let open: (Int64) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Folders by photos")
                .font(.role(.title))
            if series.bars.isEmpty {
                Text("Index photos to see their folders here.")
                    .font(.role(.explanation))
            } else {
                Text(StatisticsText.folderFinding(series))
                    .font(.role(.heading))
                ConcentrationChart(series: series)
                    .frame(height: 240)
                    .padding(.top, 4)
                Text("Largest folders")
                    .font(.role(.heading))
                    .padding(.top, 16)
                rows
            }
        }
    }

    private var rows: some View {
        let longest = columns.longestBar(hasCumulative: false)
        let labels = StatisticsText.folderLabels(series.bars)
        let largest = CGFloat(series.bars[0].count)
        return VStack(spacing: 0) {
            ForEach(Array(zip(series.bars, labels)), id: \.0.id) { bar, label in
                Button { open(bar.id) } label: {
                    // No share: among tens of thousands of folders, all have a few tenths of a percent.
                    ParetoRow(
                        name: label.name, above: label.above, barWidth: longest * CGFloat(bar.count) / largest,
                        number: StatisticsText.count(bar.count), columns: columns, lineLimit: 2
                    )
                    .padding(.vertical, 2)
                    .frame(width: columns.width)
                    .frame(minHeight: 24)
                }
                .buttonStyle(ParetoRowStyle())
                .help(StatisticsText.tooltip(bar))
            }
        }
    }
}

/// The concentration curve: the further it bends to the upper left, the fewer folders hold most
/// of the photos.
private struct ConcentrationChart: View {
    let series: ParetoSeries

    var body: some View {
        let folders = Double(series.categoriesForEightyPercent) / Double(series.categoryCount) * 100
        let eightyPercent = ParetoSeries.eightyPercent * 100
        Chart {
            ForEach(Array(series.curve.enumerated()), id: \.offset) { _, point in
                AreaMark(
                    x: .value("Folders", point.categoryShare * 100),
                    y: .value("Photos", point.cumulativeShare * 100)
                )
                .foregroundStyle(StatisticsColor.area)
                LineMark(
                    x: .value("Folders", point.categoryShare * 100),
                    y: .value("Photos", point.cumulativeShare * 100)
                )
                .foregroundStyle(StatisticsColor.line)
                .lineStyle(StrokeStyle(lineWidth: 1.5))
            }
            RuleMark(y: .value("80%", eightyPercent))
                .foregroundStyle(StatisticsColor.mark)
                .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
            PointMark(x: .value("Folders", folders), y: .value("Photos", eightyPercent))
                .foregroundStyle(StatisticsColor.line)
                .symbolSize(40)
                // Below the curve, where nothing else is.
                .annotation(position: .bottomTrailing, spacing: 4) {
                    Text(series.categoriesForEightyPercent == 1
                        ? "1 folder" : "\(StatisticsText.count(series.categoriesForEightyPercent)) folders")
                        .font(.role(.small))
                        .monospacedDigit()
                }
        }
        .chartXScale(domain: 0...100)
        .chartYScale(domain: 0...100)
        // `aligned` puts the labels below their lines, and not to the right of them as usual.
        .chartXAxis { percentAxis(.bottom, .aligned, labels: .top) }
        .chartYAxis { percentAxis(.leading, .automatic, labels: .trailing) }
        .chartXAxisLabel(position: .bottom, alignment: .center) {
            Text("Folders with photos, from the largest to the smallest").font(.role(.small)).foregroundStyle(Color.primary)
        }
        .chartYAxisLabel(position: .top, alignment: .leading) {
            Text("Cumulative share of photos").font(.role(.small)).foregroundStyle(Color.primary)
        }
        .chartOverlay { chart in
            CurveUnderPointer(chart: chart, series: series)
        }
        // Half of the last label is beyond the axis.
        .padding(.trailing, 24)
    }

    /// - Parameter labels: Which side of a label is at its line.
    private func percentAxis(
        _ position: AxisMarkPosition, _ preset: AxisMarkPreset, labels: UnitPoint
    ) -> some AxisContent {
        AxisMarks(preset: preset, position: position, values: [0, 20, 40, 60, 80, 100]) { value in
            AxisGridLine(stroke: StrokeStyle(lineWidth: 1)).foregroundStyle(StatisticsColor.grid)
            AxisValueLabel(anchor: labels) {
                if let percent = value.as(Int.self) {
                    Text("\(percent)%").font(.role(.small)).monospacedDigit().foregroundStyle(Color.primary)
                }
            }
        }
    }
}

/// Marks the point of the curve above or below the pointer, and says how many folders hold how
/// many of the photos there. A view of its own for the same reason as `BinUnderPointer`.
private struct CurveUnderPointer: View {
    let chart: ChartProxy
    let series: ParetoSeries
    /// Where the pointer is, as a part of the folders.
    @State private var categoryShare: Double?

    var body: some View {
        GeometryReader { area in
            if let frame = chart.plotFrame {
                let plot = area[frame]
                Color.clear
                    .contentShape(Rectangle())
                    .onContinuousHover { phase in
                        if case .active(let place) = phase, plot.contains(place) {
                            categoryShare = (place.x - plot.minX) / plot.width
                        } else {
                            categoryShare = nil
                        }
                    }
                if let categoryShare, let point = series.curvePoint(nearestTo: categoryShare) {
                    mark(point, in: plot.size)
                        .offset(x: plot.minX, y: plot.minY)
                        .allowsHitTesting(false)
                }
            }
        }
    }

    private func mark(_ point: ConcentrationPoint, in plot: CGSize) -> some View {
        let x = plot.width * point.categoryShare
        let y = plot.height * (1 - point.cumulativeShare)
        // At the bottom, because the curve bends to the upper left.
        return ZStack(alignment: .bottomLeading) {
            Path { path in
                path.move(to: CGPoint(x: x, y: 0))
                path.addLine(to: CGPoint(x: x, y: plot.height))
            }
            .stroke(StatisticsColor.mark, lineWidth: 1)
            Path(ellipseIn: CGRect(x: x - 4, y: y - 4, width: 8, height: 8))
                .fill(StatisticsColor.line)
            ChartCallout(
                title: StatisticsText.curveFolders(point, of: series),
                detail: StatisticsText.curvePhotos(point),
                marked: x...x, plotWidth: plot.width)
                .padding(.bottom, 6)
        }
        .frame(width: plot.width, height: plot.height)
    }
}
