import SwiftUI

/// Asks for one short text, such as a seed or the name of a collection. A small sheet
/// of its own, so that Return and Escape belong to the text while it is typed and
/// not to the settings behind it.
struct TextEntryView: View {
    let title: String
    /// What the text is for, if the title doesn't say it all.
    let note: String?
    let label: String
    /// The button that takes over the text.
    let action: String
    /// Says why a text can't be used, or nil if it can.
    let problem: (String) -> String?
    /// Says why a text wasn't taken over, if it can be tried again.
    let failure: (String) -> String?
    let onEnter: (String) -> Void
    let onCancel: () -> Void

    @State private var text: String

    init(
        title: String,
        note: String? = nil,
        label: String,
        text: String,
        action: String,
        problem: @escaping (String) -> String?,
        failure: @escaping (String) -> String? = { _ in nil },
        onEnter: @escaping (String) -> Void,
        onCancel: @escaping () -> Void
    ) {
        self.title = title
        self.note = note
        self.label = label
        self.action = action
        self.problem = problem
        self.failure = failure
        self.onEnter = onEnter
        self.onCancel = onCancel
        _text = State(initialValue: text)
    }

    var body: some View {
        let problem = problem(text)
        let shown = problem ?? failure(text)
        VStack(alignment: .leading, spacing: 12) {
            Text(title)
                .font(.role(.heading))
                .accessibilityAddTraits(.isHeader)
            if let note {
                Text(note)
                    .font(.role(.explanation))
                    .fixedSize(horizontal: false, vertical: true)
            }
            TextField(label, text: $text)
                .monospacedDigit()
                .accessibilityLabel(label)
                .accessibilityHint(shown ?? "")
            // Always takes up its line, so the buttons don't move while typing.
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                // An empty field isn't a mistake yet.
                if shown != nil, !text.isEmpty {
                    Image(systemName: "exclamationmark.triangle")
                        .accessibilityHidden(true)
                }
                Text(shown ?? " ")
                    .accessibilityHidden(shown == nil)
            }
            .font(.role(.explanation))
            .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel, action: onCancel)
                    .keyboardShortcut(.cancelAction)
                Button(action) {
                    onEnter(text)
                }
                .keyboardShortcut(.defaultAction)
                .disabled(problem != nil)
            }
        }
        .padding()
        .frame(width: 400)
        // VoiceOver doesn't notice text that appears elsewhere, so read it out.
        .onChange(of: shown) { _, shown in
            if let shown {
                Announcement.post(shown)
            }
        }
    }
}
