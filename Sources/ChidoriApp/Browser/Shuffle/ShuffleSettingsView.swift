import AppKit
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

    /// - Parameters:
    ///   - draft: Starts with the settings in use and the seed of the open folder.
    ///   - makeSeed: Returns a random seed.
    ///   - onCancel: Closes the form. Also called for Apply if nothing changed.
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
            ShufflePresetNameView(
                title: naming.title,
                name: naming.currentName,
                problem: { presets.nameProblem($0, renaming: naming.presetID) },
                onSave: { name in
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
            if !presets.unreadable.isEmpty {
                note(ShuffleText.unreadablePresets(count: presets.unreadable.count))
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
                draft.use(.named(try changed.save(draft.settings, as: name)))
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

    private var seedSection: some View {
        Section {
            VStack(alignment: .leading) {
                TextField("Seed", text: $draft.seedText)
                    // A form shows a plain number otherwise, which doesn't look editable.
                    .textFieldStyle(.roundedBorder)
                    .monospacedDigit()
                    .accessibilityLabel("Seed")
                    .accessibilityHint(
                        draft.seed == nil ? ShuffleText.seedProblem : ShuffleText.seedExplanation)
                if draft.seed == nil {
                    Label(ShuffleText.seedProblem, systemImage: "exclamationmark.triangle")
                        .font(.callout)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    note(ShuffleText.seedExplanation)
                }
            }
            HStack {
                Button("New Seed") {
                    draft.use(makeSeed())
                }
                .accessibilityHint("Fills in a random number. It counts once you apply it.")
                Button("Copy Seed") {
                    copySeed()
                }
                .disabled(draft.seed == nil)
            }
        }
        // VoiceOver doesn't notice text that appears elsewhere, so read it out.
        .onChange(of: draft.seed == nil) { _, isInvalid in
            if isInvalid {
                AccessibilityNotification.Announcement(ShuffleText.seedProblem).post()
            }
        }
    }

    private func copySeed() {
        guard let seed = draft.seed else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(String(seed.rawValue), forType: .string)
        AccessibilityNotification.Announcement("Seed copied").post()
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
                if let change = draft.change {
                    onApply(change)
                } else {
                    onCancel()
                }
            }
            .keyboardShortcut(.defaultAction)
            .disabled(draft.seed == nil)
            .help(draft.seed == nil ? ShuffleText.seedProblem : "")
            .accessibilityHint(draft.seed == nil ? ShuffleText.seedProblem : "")
        }
        .padding()
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(.callout)
            .foregroundStyle(.secondary)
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

/// Asks for the name of a preset. A small sheet of its own, so that Return and
/// Escape belong to the name while it is typed and not to the settings behind it.
struct ShufflePresetNameView: View {
    let title: String
    let problem: (String) -> ShufflePresetNameProblem?
    let onSave: (String) -> Void
    let onCancel: () -> Void

    @State private var name: String

    init(
        title: String,
        name: String,
        problem: @escaping (String) -> ShufflePresetNameProblem?,
        onSave: @escaping (String) -> Void,
        onCancel: @escaping () -> Void
    ) {
        self.title = title
        self.problem = problem
        self.onSave = onSave
        self.onCancel = onCancel
        _name = State(initialValue: name)
    }

    var body: some View {
        let problem = problem(name)
        VStack(alignment: .leading, spacing: 12) {
            Text(title)
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            TextField("Name", text: $name)
                .accessibilityLabel("Name")
                .accessibilityHint(problem.map(ShuffleText.problem) ?? "")
            // Always takes up its line, so the buttons don't move while typing.
            Group {
                switch problem {
                case let problem?:
                    Label(ShuffleText.problem(problem), systemImage: "exclamationmark.triangle")
                        // An empty field isn't a mistake yet.
                        .labelStyle(NameProblemStyle(showsIcon: problem != .empty))
                case nil:
                    Text(" ").accessibilityHidden(true)
                }
            }
            .font(.callout)
            .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel, action: onCancel)
                    .keyboardShortcut(.cancelAction)
                Button("Save") {
                    onSave(name)
                }
                .keyboardShortcut(.defaultAction)
                .disabled(problem != nil)
            }
        }
        .padding()
        .frame(width: 360)
        .onChange(of: problem) { _, problem in
            if let problem {
                AccessibilityNotification.Announcement(ShuffleText.problem(problem)).post()
            }
        }
    }
}

private struct NameProblemStyle: LabelStyle {
    let showsIcon: Bool

    func makeBody(configuration: Configuration) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            if showsIcon { configuration.icon }
            configuration.title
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
    ShuffleSettingsPreview(.uniform, seedText: "twelve")
}

#Preview("Named presets, one of them unreadable") {
    ShuffleSettingsPreview(
        .distributed(by: .captureDay), includesSubfolders: true,
        presets: PreviewFixtures.shufflePresets())
}

#Preview("Preset name that is taken") {
    ShufflePresetNameView(
        title: "Save as Preset",
        name: "trips",
        problem: { PreviewFixtures.shufflePresets().nameProblem($0) },
        onSave: { _ in },
        onCancel: {}
    )
}
#endif
