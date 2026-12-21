import AppKit
import SwiftUI
import ChidoriDomain
import ChidoriServices

/// Startup shell and the first M1 workspace state (add root folder or show it).
struct AppShellView: View {
    let model: AppModel

    var body: some View {
        Group {
            switch model.phase {
            case .opening:
                ProgressView()
                    .controlSize(.small)
                    .accessibilityLabel("Opening local catalog")
            case .ready:
                workspace
            case .failed(let error):
                StartupErrorView(title: "Can't open chidori", error: error)
            }
        }
        .frame(minWidth: 720, minHeight: 480)
        .task { await model.start() }
        .onChange(of: model.rootFolderError) { _, error in
            guard let message = error?.userMessage else {
                return
            }
            NSAccessibility.post(
                element: NSApp as Any,
                notification: .announcementRequested,
                userInfo: [
                    .announcement: message,
                    .priority: NSAccessibilityPriorityLevel.high.rawValue,
                ]
            )
        }
    }

    @ViewBuilder
    private var workspace: some View {
        switch model.libraryState {
        case .loading:
            ProgressView()
                .controlSize(.small)
                .accessibilityLabel("Loading library")
        case .noRootFolder:
            AddRootFolderView(model: model)
        case .ready(let snapshot):
            LibraryRootSummaryView(snapshot: snapshot, error: model.rootFolderError)
        case .failed(let error):
            StartupErrorView(title: "Can't load the library", error: error)
        }
    }
}

/// Plain summary copy shared by the shell and tests.
enum LibrarySummaryText {
    static func coverageText(_ coverage: IndexCoverage) -> String {
        let total = coverage.totalFolderCount
        if !coverage.isPartial {
            return "\(coverage.indexedFolderCount) of \(total) folders indexed"
        }
        if coverage.indexedFolderCount == 0
            && coverage.indexingFolderCount == 0
            && coverage.staleFolderCount == 0
            && coverage.notIndexedFolderCount > 0
            && coverage.activeJob == nil {
            return "Not indexed yet"
        }
        let summary = "Partial coverage: \(coverage.indexedFolderCount) of \(total) folders indexed"
        if let job = coverage.activeJob {
            switch job.status {
            case .running:
                return "\(summary), indexing in progress"
            case .queued:
                return "\(summary), indexing queued"
            case .interrupted:
                return "\(summary), indexing interrupted"
            case .completed:
                break
            }
        }
        if coverage.indexingFolderCount > 0 {
            return "\(summary), indexing in progress"
        }
        return summary
    }

    static func volumeText(_ status: VolumeStatus) -> String {
        switch status.availability {
        case .available:
            return "Volume available"
        case .unavailable:
            return "Volume unavailable. Mount it in Finder, then reopen chidori."
        }
    }
}

private struct StartupErrorView: View {
    let title: String
    let error: AppStartupError

    var body: some View {
        VStack(spacing: 8) {
            Text(title)
                .font(.title2.weight(.semibold))
            Text(error.userMessage)
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: 420)
        .padding(32)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(title). \(error.userMessage)")
    }
}

private struct AddRootFolderView: View {
    let model: AppModel

    var body: some View {
        VStack(spacing: 12) {
            Text("Add Root Folder")
                .font(.title2.weight(.semibold))
            Text("Choose the folder that holds your photo library. chidori indexes it in place and never changes your originals.")
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
                .frame(maxWidth: 420)
            Button("Choose Folder...") {
                Task { await model.addRootFolder() }
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled(model.isAddingRootFolder)
            .accessibilityLabel("Choose Folder")
            .accessibilityHint("Opens the folder picker to choose the library root folder.")
            if model.isAddingRootFolder {
                ProgressView()
                    .controlSize(.small)
                    .accessibilityLabel("Adding root folder")
            }
            if let error = model.rootFolderError {
                Text(error.userMessage)
                    .font(.callout)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 420)
                    .accessibilityLabel(error.userMessage)
            }
        }
        .padding(32)
    }
}

private struct LibraryRootSummaryView: View {
    let snapshot: LibrarySnapshot
    let error: AppModel.RootFolderActionError?

    var body: some View {
        VStack(spacing: 8) {
            Text(snapshot.rootFolder?.path.displayPath ?? "Library")
                .font(.title2.weight(.semibold))
            if let coverage = snapshot.coverage {
                Text(LibrarySummaryText.coverageText(coverage))
                    .font(.callout)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            if let status = snapshot.volumeStatus {
                Text(LibrarySummaryText.volumeText(status))
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            if let error {
                Text(error.userMessage)
                    .font(.callout)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 420)
                    .accessibilityLabel(error.userMessage)
            }
        }
        .accessibilityElement(children: .contain)
    }
}
