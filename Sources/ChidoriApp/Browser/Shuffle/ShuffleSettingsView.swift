import SwiftUI
import ChidoriDomain

/// Lets the user choose how photos are shuffled, for a sheet.
///
/// The view keeps a draft and hands it over only when the user applies it. Changes
/// to the presets take effect at once, because each has a question or button of its
/// own. The owner saves them and passes the new `presets` back in.
struct ShuffleSettingsView: View {
    let presets: ShufflePresets
    let makeSeed: () -> ShuffleSeed
    let onPresetsChange: (ShufflePresets) -> Void
    let onApply: (ShuffleSettingsChange) -> Void
    let onCancel: () -> Void

    // SwiftUI keeps `@State` while the view is on screen and ignores the initial
    // value of later copies, so a refresh of the app never resets the draft.
    @State private var draft: ShuffleSettingsDraft
    @State private var naming: PresetNaming?
    @State private var isConfirmingDelete = false
    @State private var isEnteringSeed = false

    /// - Parameters:
    ///   - draft: Starts with the settings in use and the seed of the open folder.
    ///   - makeSeed: Returns a random seed.
    ///   - onApply: Also called if nothing changed.
    init(
        draft: ShuffleSettingsDraft,
        presets: ShufflePresets,
        makeSeed: @escaping () -> ShuffleSeed,
        onPresetsChange: @escaping (ShufflePresets) -> Void,
        onApply: @escaping (ShuffleSettingsChange) -> Void,
        onCancel: @escaping () -> Void
    ) {
        // `_draft` is the storage behind `draft`. Only an initializer sets it.
        _draft = State(initialValue: draft)
        self.presets = presets
        self.makeSeed = makeSeed
        self.onPresetsChange = onPresetsChange
        self.onApply = onApply
        self.onCancel = onCancel
    }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                presetSection
                strategySection
                if draft.strategy.hasRunLimit {
                    optionsSection
                }
                subfoldersSection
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
        .sheet(item: $naming) { naming in
            ShuffleTextEntryView(
                title: naming.title,
                label: "Name",
                text: naming.currentName,
                action: "Save",
                problem: { name in
                    presets.nameProblem(name, renaming: naming.presetID).map(ShuffleText.problem)
                },
                onEnter: { name in
                    savePreset(naming, as: name)
                    self.naming = nil
                },
                onCancel: { self.naming = nil }
            )
        }
    }

    // MARK: - Presets

    private var preset: ShufflePreset? {
        draft.preset(in: presets)
    }

    /// The chosen preset if it is one that can be renamed and deleted.
    private var namedPreset: NamedShufflePreset? {
        if case let .named(preset) = preset { preset } else { nil }
    }

    private var presetSection: some View {
        Section {
            Picker("Preset", selection: presetSelection) {
                if preset == nil {
                    // `nil as T?` gives the tag the type of the selection. With
                    // another type, the picker wouldn't find it.
                    Text("Custom").tag(nil as ShufflePreset.ID?)
                }
                ForEach(presets.all) { preset in
                    if preset.id == presets.named.first.map({ .named($0.id) }) {
                        Divider()
                    }
                    Text(preset.name).tag(preset.id as ShufflePreset.ID?)
                }
            }
            // A form shows the title of a control as separate text. The label ties
            // it to the control, here and below.
            .accessibilityLabel("Preset")
            // Side by side, or one below the other if larger text needs it.
            ViewThatFits(in: .horizontal) {
                HStack { presetButtons }
                VStack(alignment: .leading) { presetButtons }
            }
        }
    }

    /// Reads the preset from the draft, and changes the draft when one is chosen.
    private var presetSelection: Binding<ShufflePreset.ID?> {
        Binding(
            get: { preset?.id },
            set: { id in
                if let preset = presets.all.first(where: { $0.id == id }) {
                    draft.use(preset)
                }
            }
        )
    }

    @ViewBuilder
    private var presetButtons: some View {
        Button("Save as Preset…") {
            naming = .save
        }
        Button("Rename…") {
            naming = namedPreset.map(PresetNaming.rename)
        }
        .disabled(namedPreset == nil)
        .accessibilityLabel("Rename Preset")
        Button("Delete…") {
            isConfirmingDelete = true
        }
        .disabled(namedPreset == nil)
        .accessibilityLabel("Delete Preset")
        .confirmationDialog(
            "Delete the preset “\(namedPreset?.name.rawValue ?? "")”?",
            isPresented: $isConfirmingDelete,
            presenting: namedPreset
        ) { preset in
            Button("Delete Preset", role: .destructive) {
                var changed = presets
                changed.delete(preset.id)
                onPresetsChange(changed)
            }
        } message: { _ in
            Text("You can’t undo this. The settings stay as they are.")
        }
    }

    private func savePreset(_ naming: PresetNaming, as name: String) {
        var changed = presets
        do {
            switch naming {
            case .save:
                try draft.savePreset(as: name, in: &changed)
            case let .rename(preset):
                try changed.rename(preset.id, to: name)
            }
            onPresetsChange(changed)
        } catch {
            // The name was checked while it was typed, so this can't happen.
        }
    }

    // MARK: - Strategy and options

    private var strategySection: some View {
        Section {
            Picker("Strategy", selection: $draft.strategy) {
                ForEach(ShuffleStrategy.allCases, id: \.self) { strategy in
                    VStack(alignment: .leading) {
                        Text(ShuffleText.name(strategy))
                        note(ShuffleText.explanation(strategy))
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
                    Picker("Balance by", selection: $draft.grouping) {
                        ForEach(ShuffleGrouping.allCases, id: \.self) { grouping in
                            Text(ShuffleText.name(grouping)).tag(grouping)
                        }
                    }
                    .accessibilityLabel("Balance by")
                    if let explanation = ShuffleText.explanation(draft.grouping) {
                        note(explanation)
                    }
                }
            }
            if draft.strategy.hasStrength {
                VStack(alignment: .leading) {
                    LabeledContent("Strength") {
                        Slider(value: $draft.strengthPercent, in: 0...100, step: 10)
                            .accessibilityLabel("Strength")
                            .accessibilityValue("\(Int(draft.strengthPercent)) percent")
                            .accessibilityHint(ShuffleText.strengthExplanation)
                        Text("\(Int(draft.strengthPercent))%")
                            .monospacedDigit()
                            // The slider gives way instead of the number.
                            .fixedSize()
                            .accessibilityHidden(true)
                    }
                    note(ShuffleText.strengthExplanation)
                }
            }
            VStack(alignment: .leading) {
                Toggle("Limit photos in a row", isOn: $draft.limitsRuns)
                    .accessibilityLabel("Limit photos in a row")
                    .accessibilityHint(ShuffleText.runLimitExplanation)
                if draft.limitsRuns {
                    let limit = ShuffleText.runLimit(
                        draft.runLimit, grouping: draft.settings.configuration.grouping)
                    Stepper(
                        limit,
                        value: $draft.runLimit,
                        // A saved limit may be higher than anyone would set here.
                        in: 1...max(100, draft.runLimit)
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
            VStack(alignment: .leading) {
                Toggle("Include photos from subfolders", isOn: $draft.includesSubfolders)
                    .accessibilityLabel("Include photos from subfolders")
                    .accessibilityHint(
                        draft.settings.hasOnlyOneFolderToBalance ? ShuffleText.onlyOneFolder : "")
                if draft.settings.hasOnlyOneFolderToBalance {
                    Label(ShuffleText.onlyOneFolder, systemImage: "info.circle")
                        .font(.callout)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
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
                .accessibilityHint("Picks a random number. It counts once you apply it.")
                Button("Enter Seed…") {
                    isEnteringSeed = true
                }
                .sheet(isPresented: $isEnteringSeed) {
                    ShuffleTextEntryView(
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
        }
        .padding()
    }

    /// Smaller than the titles, because it has the same color. Gray would be hard to read.
    private func note(_ text: String) -> some View {
        Text(text)
            .font(.subheadline)
            // Wraps onto more lines instead of being cut off.
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// What the name that is being typed is for. `Identifiable` lets a sheet show it.
private enum PresetNaming: Identifiable {
    case save
    case rename(NamedShufflePreset)

    /// The preset that is renamed. A new one has none yet.
    var presetID: UUID? {
        if case let .rename(preset) = self { preset.id } else { nil }
    }

    var id: UUID? { presetID }

    var title: String {
        switch self {
        case .save: "Save as Preset"
        case .rename: "Rename Preset"
        }
    }

    var currentName: String {
        if case let .rename(preset) = self { preset.name.rawValue } else { "" }
    }
}

/// Asks for one short text, such as the name of a preset or a seed. A small sheet
/// of its own, so that Return and Escape belong to the text while it is typed and
/// not to the settings behind it.
struct ShuffleTextEntryView: View {
    let title: String
    let label: String
    /// The button that takes over the text.
    let action: String
    /// Says why a text can't be used, or nil if it can.
    let problem: (String) -> String?
    let onEnter: (String) -> Void
    let onCancel: () -> Void

    @State private var text: String

    init(
        title: String,
        label: String,
        text: String,
        action: String,
        problem: @escaping (String) -> String?,
        onEnter: @escaping (String) -> Void,
        onCancel: @escaping () -> Void
    ) {
        self.title = title
        self.label = label
        self.action = action
        self.problem = problem
        self.onEnter = onEnter
        self.onCancel = onCancel
        _text = State(initialValue: text)
    }

    var body: some View {
        let problem = problem(text)
        VStack(alignment: .leading, spacing: 12) {
            Text(title)
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            TextField(label, text: $text)
                .monospacedDigit()
                .accessibilityLabel(label)
                .accessibilityHint(problem ?? "")
            // Always takes up its line, so the buttons don't move while typing.
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                // An empty field isn't a mistake yet.
                if problem != nil, !text.isEmpty {
                    Image(systemName: "exclamationmark.triangle")
                        .accessibilityHidden(true)
                }
                Text(problem ?? " ")
                    .accessibilityHidden(problem == nil)
            }
            .font(.callout)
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
        .onChange(of: problem) { _, problem in
            if let problem {
                AccessibilityNotification.Announcement(problem).post()
            }
        }
    }
}

#if DEBUG
#Preview("Uniform") {
    ShuffleSettingsPreview(.uniform)
}

#Preview("Stratified by folder, without subfolders") {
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
    ShuffleSettingsPreview(.hierarchical(), includesSubfolders: true)
}

#Preview("Invalid seed") {
    ShuffleTextEntryView(
        title: "Enter Seed",
        label: "Seed",
        text: "twelve",
        action: "Use Seed",
        problem: { ShuffleSeed(typed: $0) == nil ? ShuffleText.seedProblem : nil },
        onEnter: { _ in },
        onCancel: {}
    )
}

#Preview("Named presets") {
    ShuffleSettingsPreview(
        .distributed(by: .captureDay), includesSubfolders: true,
        presets: PreviewFixtures.shufflePresets())
}

#Preview("Preset name that is taken") {
    ShuffleTextEntryView(
        title: "Save as Preset",
        label: "Name",
        text: "trips",
        action: "Save",
        problem: { PreviewFixtures.shufflePresets().nameProblem($0).map(ShuffleText.problem) },
        onEnter: { _ in },
        onCancel: {}
    )
}
#endif
