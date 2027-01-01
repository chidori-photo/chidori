import SwiftUI
import ChidoriServices

/// The window of the event log: what is looked for, the entries, and what a row has no room for.
public struct EventLogView: View {
    /// What `openWindow` finds the window by.
    public static let windowID = "event-log"

    private let model: AppModel?
    /// Shows a folder in the library's window, or says why it can't.
    private let showFolder: (LoggedFolder) -> LoggedFolderProblem?
    @State private var browser: EventLogBrowser
    /// How wide the column for the text is.
    @State private var textRoom = 0.0

    /// - Parameters:
    ///   - model: It knows the user's names for the color labels, and the folders.
    ///   - showWindow: Brings the library's window to the front, or opens it again.
    public init(eventLog: AppEventLog, model: AppModel, showWindow: @escaping @MainActor () -> Void) {
        self.model = model
        showFolder = { model.showLoggedFolder($0, showWindow: showWindow) }
        _browser = State(initialValue: EventLogBrowser(log: eventLog.log, texts: EventLogText(labels: model.labelText)))
    }

    /// For previews and tests.
    init(_ browser: EventLogBrowser, showFolder: @escaping (LoggedFolder) -> LoggedFolderProblem? = { _ in nil }) {
        model = nil
        self.showFolder = showFolder
        _browser = State(initialValue: browser)
    }

    public var body: some View {
        VStack(spacing: 0) {
            EventLogFilterRow(browser: browser)
            Divider()
            EventLogTable(
                events: browser.events, today: browser.today, calendar: browser.calendar,
                selectedIDs: $browser.selectedIDs, onTextRoom: { textRoom = $0 }, onGoToFolder: goToFolder,
                onShowCategory: browser.showOnly(category:), onShowFolder: browser.showOnly(folder:)
            )
            .overlay { placeholder }
            Divider()
            details
        }
        // As wide as the smallest library window. There, the filter has room for everything at once.
        .frame(minWidth: 960, minHeight: 320)
        .task { await browser.follow() }
        .onChange(of: model?.labelText) { _, labels in
            if let labels { browser.texts = EventLogText(labels: labels) }
        }
        // macOS says this at midnight, or when the Mac wakes up after it, but not on the main thread.
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged).receive(on: RunLoop.main)) { _ in
            browser.dayMayHaveChanged()
        }
    }

    private func goToFolder(_ folder: LoggedFolder) { browser.folderProblem = showFolder(folder) }

    /// In place of the entries if there are none.
    @ViewBuilder
    private var placeholder: some View {
        if browser.isUnreadable {
            note(EventLogText.unreadable) { Button("Try Again", action: browser.tryAgain) }
        } else if browser.isComplete, browser.events.isEmpty {
            if browser.filter.isActive {
                note(EventLogText.nothingFound) { Button(EventLogText.reset, action: browser.reset) }
            } else {
                note(EventLogText.empty) {}
            }
        }
    }

    private func note(_ text: String, @ViewBuilder button: () -> some View) -> some View {
        VStack(spacing: 12) {
            Text(text)
            button()
        }
        .font(.role(.explanation))
        .multilineTextAlignment(.center)
        .frame(maxWidth: 420)
        .padding(16)
    }

    /// What the row of the selected entry lacks. Always there and equally high, so that selecting one moves
    /// nothing.
    private var details: some View {
        HStack(alignment: .top, spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    if let problem = browser.folderProblem {
                        Label(EventLogText.text(for: problem), systemImage: MessageKind.problem.symbol)
                    }
                    if let event = browser.selectedEvent {
                        if let folder = event.folder { Text(folder.path) }
                        Text(EventLogText.span(of: event)).monospacedDigit()
                        // Before the text, which can be longer than the area.
                        if let advice = event.advice { Text(advice) }
                        // The row has it already if it isn't cut off there.
                        if EventLogTable.textWidth(of: event) > textRoom { Text(event.text) }
                    } else if !browser.events.isEmpty {
                        Text(browser.selectedIDs.count > 1
                            ? "\(browser.selectedIDs.count.formatted()) entries selected" : EventLogText.nothingSelected)
                            .font(.role(.explanation))
                    }
                }
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .topLeading)
                // Below the texts of the table.
                .padding(.horizontal, 8)
                .padding(.vertical, 12)
            }
            // Each entry begins at its top, however far the one before was scrolled.
            .id(browser.selectedEvent?.id)
            if let folder = browser.selectedEvent?.folder {
                Button(AppModel.goToFolderTitle) { goToFolder(folder) }
                    // In line with the path.
                    .padding(.top, 8)
                    .padding(.trailing, 12)
            }
        }
        .frame(height: 96)
    }
}

/// Everything that finds an entry, in one row.
private struct EventLogFilterRow: View {
    @Bindable var browser: EventLogBrowser
    @State private var width = 0.0

    /// Whether the dates, or they and a folder, leave no room for the usual widths. The number doesn't matter, so
    /// that nothing changes its place while a search goes on.
    private var isTight: Bool {
        browser.filter.when == .dates && width < (browser.filter.folder == nil ? 1_042 : 1_202)
    }

    var body: some View {
        HStack(spacing: 8) {
            SearchField(prompt: "Search", text: $browser.filter.search)
                .frame(minWidth: 75, idealWidth: 220, maxWidth: 260)
            // All three are a `Menu`, because a `Picker` has other arrows, and several categories can be chosen.
            // Each is as wide as its longest title, so that a choice moves nothing.
            Menu(EventLogText.categories(browser.filter.categories)) {
                ForEach(EventCategory.allCases, id: \.self) { category in
                    Toggle(EventLogText.name(of: category), isOn: isChosen(category))
                }
            }
            .modifier(MenuWidth(width: isTight ? nil : 174))
            .accessibilityLabel("Category")
            Menu(EventLogText.name(of: browser.filter.level)) {
                choices("Level", $browser.filter.level, EventLogText.name(of:))
            }
            .modifier(MenuWidth(width: isTight ? nil : 170))
            .accessibilityLabel("Level")
            Menu(EventLogText.name(of: browser.filter.when)) {
                choices("Time", $browser.filter.when, EventLogText.name(of:))
            }
            .modifier(MenuWidth(width: isTight ? nil : 128))
            .accessibilityLabel("Time")
            if browser.filter.when == .dates {
                HStack(spacing: 4) {
                    DatePicker("First day", selection: $browser.filter.firstDay, displayedComponents: .date)
                    Text("–")
                    DatePicker("Last day", selection: $browser.filter.lastDay, displayedComponents: .date)
                }
                .fixedSize()
            }
            if let folder = browser.filter.folder {
                Button { browser.filter.folder = nil } label: {
                    Label(folder.lastComponent, systemImage: "xmark")
                        .labelStyle(.titleAndIcon)
                        .lineLimit(1)
                }
                .frame(minWidth: 60, maxWidth: 160, alignment: .leading)
                .layoutPriority(1)
                .help("Only \(folder.displayPath) and the folders inside it. Click to show all folders.")
            }
            Spacer(minLength: 0)
            Text(EventLogText.count(
                browser.events.count, of: browser.filter.isActive ? browser.total : nil, isComplete: browser.isComplete,
                isShort: isTight))
                .monospacedDigit()
                .fixedSize()
            // Invisible and not gone, so that the number stays where it is.
            Button(EventLogText.reset, action: browser.reset)
                .fixedSize()
                .disabled(!browser.filter.isActive)
                .opacity(browser.filter.isActive ? 1 : 0)
        }
        .labelsHidden()
        .datePickerStyle(.field)
        .font(.role(.explanation))
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .onGeometryChange(for: Double.self) { $0.size.width } action: { width = $0 }
    }

    /// One of these, with a check mark.
    private func choices<Choice: CaseIterable & Hashable>(
        _ title: String, _ chosen: Binding<Choice>, _ name: @escaping (Choice) -> String
    ) -> some View where Choice.AllCases: RandomAccessCollection {
        Picker(title, selection: chosen) {
            ForEach(Choice.allCases, id: \.self) { Text(name($0)) }
        }
        .pickerStyle(.inline)
    }

    private func isChosen(_ category: EventCategory) -> Binding<Bool> {
        Binding(
            get: { browser.filter.categories.contains(category) },
            set: { isOn in
                if isOn { browser.filter.categories.insert(category) } else { browser.filter.categories.remove(category) }
            })
    }
}

/// Gives a menu this width, or that of its title if it is nil.
private struct MenuWidth: ViewModifier {
    let width: CGFloat?

    func body(content: Content) -> some View {
        content
            // Otherwise a `Menu` is always as wide as its title, whatever its frame.
            .buttonSizing(.flexible)
            .frame(width: width)
            .fixedSize(horizontal: width == nil, vertical: false)
    }
}

#if DEBUG
#Preview("Entries") {
    EventLogView(PreviewFixtures.eventLog()).frame(width: 960, height: 480)
}

#Preview("Nothing yet") {
    EventLogView(PreviewFixtures.eventLog([])).frame(width: 960, height: 480)
}

#Preview("Nothing found") {
    EventLogView(PreviewFixtures.eventLog { $0.search = "Meadow" }).frame(width: 960, height: 480)
}
#endif
