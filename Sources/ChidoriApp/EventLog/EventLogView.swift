import AppKit
import SwiftUI
import ChidoriServices

/// The window of the event log: what is looked for, the entries, and all of the selected one.
public struct EventLogView: View {
    /// What `openWindow` finds the window by.
    public static let windowID = "event-log"

    private let model: AppModel?
    @State private var browser: EventLogBrowser

    /// - Parameter model: It knows the user's names for the color labels.
    public init(eventLog: AppEventLog, model: AppModel) {
        self.model = model
        _browser = State(initialValue: EventLogBrowser(log: eventLog.log, texts: EventLogText(labels: model.labelText)))
    }

    /// For previews and tests.
    init(_ browser: EventLogBrowser) {
        model = nil
        _browser = State(initialValue: browser)
    }

    public var body: some View {
        VStack(spacing: 0) {
            EventLogFilterRow(browser: browser)
            Divider()
            EventLogTable(
                events: browser.events, selectedIDs: $browser.selectedIDs,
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
    }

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

    /// Always there and equally high, so that selecting an entry moves nothing.
    private var details: some View {
        ScrollView {
            Group {
                if let event = browser.selectedEvent {
                    VStack(alignment: .leading, spacing: 4) {
                        Text([event.time, event.kind, EventLogText.name(of: event.severity)]
                            .compactMap(\.self).joined(separator: " · "))
                            .font(.role(.heading).monospacedDigit())
                        Text(event.text)
                    }
                    .textSelection(.enabled)
                } else if !browser.events.isEmpty {
                    Text(browser.selectedIDs.count > 1
                        ? "\(browser.selectedIDs.count.formatted()) entries selected" : EventLogText.nothingSelected)
                        .font(.role(.explanation))
                }
            }
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .padding(12)
        }
        .frame(height: 96)
    }
}

/// Everything that finds an entry, in one row.
private struct EventLogFilterRow: View {
    @Bindable var browser: EventLogBrowser

    var body: some View {
        HStack(spacing: 8) {
            EventSearchField(text: $browser.filter.search)
                .frame(minWidth: 120, idealWidth: 220, maxWidth: 260)
            Menu(EventLogText.categories(browser.filter.categories)) {
                ForEach(EventCategory.allCases, id: \.self) { category in
                    Toggle(EventLogText.name(of: category), isOn: isChosen(category))
                }
            }
            .frame(minWidth: 90, maxWidth: 150, alignment: .leading)
            .accessibilityLabel("Category")
            Picker("Level", selection: $browser.filter.level) {
                ForEach(EventLogFilter.Level.allCases, id: \.self) { Text(EventLogText.name(of: $0)) }
            }
            .frame(minWidth: 110, maxWidth: 175, alignment: .leading)
            Picker("Time", selection: $browser.filter.when) {
                ForEach(EventLogFilter.When.allCases, id: \.self) { Text(EventLogText.name(of: $0)) }
            }
            .frame(minWidth: 100, maxWidth: 130, alignment: .leading)
            if browser.filter.when == .dates {
                DatePicker("First day", selection: $browser.filter.firstDay, displayedComponents: .date)
                    .fixedSize()
                Text("to")
                DatePicker("Last day", selection: $browser.filter.lastDay, displayedComponents: .date)
                    .fixedSize()
            }
            if let folder = browser.filter.folder {
                Button { browser.filter.folder = nil } label: {
                    Label(folder.lastComponent, systemImage: "xmark")
                        .labelStyle(.titleAndIcon)
                        .lineLimit(1)
                }
                .frame(minWidth: 80, maxWidth: 160, alignment: .leading)
                .help("Only \(folder.displayPath) and the folders inside it. Click to show all folders.")
            }
            Spacer(minLength: 0)
            Text(EventLogText.count(
                browser.events.count, isFiltered: browser.filter.isActive, isComplete: browser.isComplete))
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
    }

    private func isChosen(_ category: EventCategory) -> Binding<Bool> {
        Binding(
            get: { browser.filter.categories.contains(category) },
            set: { isOn in
                if isOn { browser.filter.categories.insert(category) } else { browser.filter.categories.remove(category) }
            })
    }
}

/// macOS's own field for searching. ⌘F goes there, which SwiftUI's `TextField` can't do by itself.
private struct EventSearchField: NSViewRepresentable {
    @Binding var text: String

    func makeCoordinator() -> Coordinator { Coordinator($text) }

    func makeNSView(context: Context) -> NSSearchField {
        let field = Field()
        field.placeholderString = "Search"
        field.delegate = context.coordinator
        return field
    }

    func updateNSView(_ field: NSSearchField, context: Context) {
        context.coordinator.text = $text
        if field.stringValue != text { field.stringValue = text }
    }

    @MainActor
    final class Coordinator: NSObject, NSSearchFieldDelegate {
        var text: Binding<String>

        init(_ text: Binding<String>) { self.text = text }

        func controlTextDidChange(_ notification: Notification) {
            if let field = notification.object as? NSSearchField { text.wrappedValue = field.stringValue }
        }
    }

    private final class Field: NSSearchField {
        /// macOS asks the window in front about a key with ⌘ before it asks the menus. There, ⌘F is for
        /// the photos.
        override func performKeyEquivalent(with event: NSEvent) -> Bool {
            guard event.charactersIgnoringModifiers == "f",
                  event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting(.capsLock) == .command else {
                return super.performKeyEquivalent(with: event)
            }
            return window?.makeFirstResponder(self) ?? false
        }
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
