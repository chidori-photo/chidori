import SwiftUI
import ChidoriDomain
import ChidoriServices

/// The window of the statistics: totals, keyword and folder Pareto charts, and file-size
/// histograms. It only reads the catalog, calculates while it is open, and stops when it closes.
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
                    Button("Dismiss") { self.targetProblem = nil }
                        .keyboardShortcut(.cancelAction)
                        .help("Dismiss this message (Esc)")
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
            case .ready(let report, let asOf):
                StatisticsContentView(
                    report: report,
                    asOf: asOf,
                    isUpdating: statistics.isUpdating,
                    couldNotUpdate: statistics.couldNotUpdate,
                    update: retry,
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
        await statistics.load(at: .now) { try await service.execute() }
    }

    private func retry() {
        loadRequest += 1
    }
}

/// The loaded statistics, without the window's loading and error states. Also for previews.
struct StatisticsContentView: View {
    let report: StatisticsReport
    let asOf: Date
    var isUpdating = false
    var couldNotUpdate = false
    var update: () -> Void = {}
    let openFolder: (Int64) -> Void
    let openKeyword: (Int64) -> Void

    var body: some View {
        // The rows of both charts share one width for names, so that their bars begin at the
        // same place. It follows the window: long names of folders need the room.
        GeometryReader { window in
            let columns = ParetoColumns(width: window.size.width - 2 * Self.margin)
            ScrollView {
                VStack(alignment: .leading, spacing: 28) {
                    totals
                    Divider()
                    KeywordSection(series: report.keywords, columns: columns, open: openKeyword)
                    Divider()
                    FolderSection(series: report.folders, columns: columns, open: openFolder)
                    Divider()
                    FileSizeSection(kind: .photos, statistics: report.photoSizes)
                    Divider()
                    FileSizeSection(kind: .videos, statistics: report.videoSizes)
                }
                .frame(width: columns.width, alignment: .leading)
                .padding(Self.margin)
            }
        }
    }

    private static let margin: CGFloat = 24

    private var totals: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Text("Library")
                    .font(.role(.title))
                Spacer(minLength: 16)
                if couldNotUpdate {
                    Image(systemName: MessageKind.problem.symbol)
                    Text(StatisticsText.couldNotUpdate)
                }
                if isUpdating {
                    ProgressView()
                        .controlSize(.small)
                }
                Text(StatisticsText.asOf(asOf, now: .now))
                    .monospacedDigit()
                Button(StatisticsText.update, action: update)
                    .disabled(isUpdating)
                    .help("Work out the numbers again")
            }
            .font(.role(.explanation))
            HStack(alignment: .top, spacing: 56) {
                Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 16, verticalSpacing: 6) {
                    total("Photos", share(report.totals.photos))
                    total("Videos", share(report.totals.videos))
                    total("Size", StatisticsText.bytes(report.totals.sizeInBytes))
                }
                Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 16, verticalSpacing: 6) {
                    total("Folders", StatisticsText.count(report.totals.folders))
                    total("With a label, rating or keyword", share(report.totals.annotated))
                    total("With a keyword", share(report.totals.withKeyword))
                    total("Without a keyword", share(report.totals.withoutKeyword))
                }
            }
        }
    }

    /// A number of files and which part of all photos and videos that is.
    private func share(_ number: Int) -> String {
        StatisticsText.countAndShare(number, of: report.totals.files)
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

#if DEBUG
#Preview("Statistics") {
    StatisticsContentView(
        report: PreviewFixtures.statisticsReport(),
        asOf: .now,
        openFolder: { _ in },
        openKeyword: { _ in }
    )
    .frame(width: 1_040, height: 760)
}

#Preview("Statistics in dark appearance") {
    StatisticsContentView(
        report: PreviewFixtures.statisticsReport(),
        asOf: .now,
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
