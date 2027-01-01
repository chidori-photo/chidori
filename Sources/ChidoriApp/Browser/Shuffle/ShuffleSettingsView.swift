import SwiftUI
import ChidoriDomain

/// Lets the user choose how photos are shuffled, for a sheet.
///
/// The view keeps a draft and hands it over only when the user applies it.
struct ShuffleSettingsView: View {
    let makeSeed: () -> ShuffleSeed
    let onApply: (ShuffleSettingsChange) -> Void
    let onCancel: () -> Void

    // SwiftUI keeps `@State` while the view is on screen and ignores the initial
    // value of later copies, so a refresh of the app never resets the draft.
    @State private var draft: ShuffleSettingsDraft
    @State private var isEnteringSeed = false

    /// - Parameters:
    ///   - draft: Starts with the settings and the seed in use.
    ///   - makeSeed: Returns a random seed.
    ///   - onApply: Also called if nothing changed.
    init(
        draft: ShuffleSettingsDraft,
        makeSeed: @escaping () -> ShuffleSeed,
        onApply: @escaping (ShuffleSettingsChange) -> Void,
        onCancel: @escaping () -> Void
    ) {
        // `_draft` is the storage behind `draft`. Only an initializer sets it.
        _draft = State(initialValue: draft)
        self.makeSeed = makeSeed
        self.onApply = onApply
        self.onCancel = onCancel
    }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                strategySection
                if draft.strategy.hasRunLimit {
                    optionsSection
                }
                if draft.turnsOnSubfolders {
                    subfoldersSection
                }
                seedSection
            }
            .formStyle(.grouped)
            Divider()
            buttons
        }
        // The form scrolls if larger text doesn't fit.
        .frame(minWidth: 520, minHeight: 400, idealHeight: 760)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Shuffle Settings")
    }

    // MARK: - Strategy and options

    private var strategySection: some View {
        Section {
            Picker("Strategy", selection: $draft.strategy) {
                ForEach(ShuffleStrategy.allCases, id: \.self) { strategy in
                    VStack(alignment: .leading) {
                        Text(ShuffleText.name(strategy))
                        note(ShuffleText.explanation(strategy, by: draft.options.grouping))
                    }
                    .tag(strategy)
                }
            }
            .pickerStyle(.inline)
        }
    }

    private var optionsSection: some View {
        Section {
            if draft.strategy.hasGrouping {
                VStack(alignment: .leading) {
                    Picker("Balance by", selection: $draft.options.grouping) {
                        ForEach(ShuffleGrouping.allCases, id: \.self) { grouping in
                            Text(ShuffleText.name(grouping)).tag(grouping)
                        }
                    }
                    // A form shows the title of a control as separate text. The label ties
                    // it to the control, here and below.
                    .accessibilityLabel("Balance by")
                    if let explanation = ShuffleText.explanation(
                        draft.options.grouping, inCollection: draft.isForCollection
                    ) {
                        note(explanation)
                    }
                }
            }
            if draft.strategy.hasStrength {
                VStack(alignment: .leading) {
                    LabeledContent("Strength") {
                        VStack {
                            Slider(value: $draft.options.strengthPercent, in: 0...100, step: 10)
                                .accessibilityLabel("Strength")
                                .accessibilityValue("\(Int(draft.options.strengthPercent)) percent")
                                .accessibilityHint(ShuffleText.strengthExplanation)
                            HStack(alignment: .top) {
                                note(ShuffleText.weakest(by: draft.options.grouping))
                                    .multilineTextAlignment(.leading)
                                Spacer()
                                note(ShuffleText.strongest)
                                    .multilineTextAlignment(.trailing)
                            }
                            // macOS shows values in a paler gray, which is hard to read.
                            .foregroundStyle(Color.primary)
                        }
                        // Room for the longest texts side by side. Without a width of its own,
                        // the slider would change with them and squeeze the title.
                        .frame(width: 300)
                        Text("\(Int(draft.options.strengthPercent))%")
                            .monospacedDigit()
                            // The slider gives way instead of the number.
                            .fixedSize()
                            .accessibilityHidden(true)
                    }
                    note(ShuffleText.strengthExplanation)
                }
            }
            VStack(alignment: .leading) {
                Toggle("Limit photos in a row", isOn: $draft.options.limitsRuns)
                    .accessibilityLabel("Limit photos in a row")
                    .accessibilityHint(ShuffleText.runLimitExplanation)
                if draft.options.limitsRuns {
                    let limit = ShuffleText.runLimit(
                        draft.options.runLimit, grouping: draft.settings.configuration.grouping)
                    Stepper(
                        limit,
                        value: $draft.options.runLimit,
                        // A saved limit may be higher than anyone would set here.
                        in: 1...max(100, draft.options.runLimit)
                    )
                    .monospacedDigit()
                    .accessibilityLabel(limit)
                    note(ShuffleText.runLimitExplanation)
                }
            }
        }
    }

    private var subfoldersSection: some View {
        Section {
            Label(ShuffleText.turnsOnSubfolders, systemImage: "info.circle")
                .font(.role(.explanation))
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: - Seed

    /// Shows the seed as text and not in a field, because a sheet starts in its first
    /// text field, where a stray key would replace the number.
    private var seedSection: some View {
        Section {
            VStack(alignment: .leading) {
                LabeledContent("Seed") {
                    Text(String(draft.seed.rawValue))
                        .monospacedDigit()
                        // macOS shows values in a paler gray, which is hard to read.
                        .foregroundStyle(Color.primary)
                        .textSelection(.enabled)
                        .accessibilityLabel("Seed")
                        .accessibilityValue(String(draft.seed.rawValue))
                }
                note(ShuffleText.seedExplanation)
            }
            HStack {
                Button("New Seed") {
                    draft.seed = makeSeed()
                }
                .accessibilityHint("Picks a random number. It counts for all folders and smart collections once you apply it.")
                Button("Enter Seed…") {
                    isEnteringSeed = true
                }
                .sheet(isPresented: $isEnteringSeed) {
                    TextEntryView(
                        title: "Enter Seed",
                        label: "Seed",
                        // Selected at first, so ⌘C copies it and typing replaces it.
                        text: String(draft.seed.rawValue),
                        action: "Use Seed",
                        problem: { ShuffleSeed(typed: $0) == nil ? ShuffleText.seedProblem : nil },
                        onEnter: { text in
                            draft.seed = ShuffleSeed(typed: text) ?? draft.seed
                            isEnteringSeed = false
                        },
                        onCancel: { isEnteringSeed = false }
                    )
                }
            }
        }
    }

    // MARK: - Buttons

    private var buttons: some View {
        HStack {
            Button("Reset") {
                draft.reset()
            }
            .disabled(!draft.hasChanges)
            .help("Go back to the settings in use")
            .accessibilityHint("Goes back to the settings and the seed in use.")
            Spacer()
            Button("Cancel", role: .cancel, action: onCancel)
                .keyboardShortcut(.cancelAction)
            Button("Apply") {
                onApply(draft.change)
            }
            .keyboardShortcut(.defaultAction)
            // With the keyboard on this button, VoiceOver doesn't read the note above.
            .accessibilityHint(draft.turnsOnSubfolders ? ShuffleText.turnsOnSubfolders : "")
        }
        .padding()
    }

    /// Smaller than the titles, because it has the same color. Gray would be hard to read.
    private func note(_ text: String) -> some View {
        Text(text)
            .font(.role(.small))
            // Wraps onto more lines instead of being cut off.
            .fixedSize(horizontal: false, vertical: true)
    }
}

#if DEBUG
#Preview("Uniform") {
    ShuffleSettingsPreview(.uniform)
}

#Preview("Stratified by folder, turns on subfolders") {
    ShuffleSettingsPreview(.stratified(by: .folder))
}

#Preview("Weighted, with a limit") {
    ShuffleSettingsPreview(
        .weighted(by: .colorLabel, strength: PreviewFixtures.shuffleStrength,
                  runLimit: PreviewFixtures.shuffleRunLimit))
}

#Preview("Distributed") {
    ShuffleSettingsPreview(.distributed(by: .captureMonth))
}

#Preview("Hierarchical") {
    ShuffleSettingsPreview(.hierarchical(), showsSubfolders: true)
}

#Preview("Invalid seed") {
    TextEntryView(
        title: "Enter Seed",
        label: "Seed",
        text: "twelve",
        action: "Use Seed",
        problem: { ShuffleSeed(typed: $0) == nil ? ShuffleText.seedProblem : nil },
        onEnter: { _ in },
        onCancel: {}
    )
}
#endif
