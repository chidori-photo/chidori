import AppKit
import SwiftUI

/// The part of the Settings window for the thumbnail cache: the space it uses, its limit, and
/// a button that empties it.
struct ThumbnailCacheSettingsView: View {
    let model: AppModel
    @State private var isAskingToEmpty = false

    var body: some View {
        let limit = model.thumbnailCacheSettings.capBytes
        Section("Thumbnails") {
            if let problem = model.thumbnailCacheProblem {
                problemText(problem)
            } else if model.isCatalogOpen {
                LabeledContent("Space") {
                    let isRemoving = model.thumbnailSpace == .removing
                    Text(spaceText)
                        .monospacedDigit()
                        // macOS shows values in a paler gray, which is hard to read.
                        .foregroundStyle(Color.primary)
                        .padding(.leading, isRemoving ? 22 : 0)
                        // Over the text's own space, because the spinner is higher and would
                        // move everything below.
                        .overlay(alignment: .leading) {
                            if isRemoving {
                                ProgressView()
                                    .controlSize(.small)
                                    // The text beside it says the same.
                                    .accessibilityHidden(true)
                            }
                        }
                }
            }
            Picker(
                "Cache size limit",
                selection: Binding(
                    get: { limit },
                    set: { bytes in
                        Task { await model.updateThumbnailCacheCap(bytes) }
                    }
                )
            ) {
                ForEach(ThumbnailCacheSettings.choices(with: limit), id: \.self) { bytes in
                    Text(Self.label(for: bytes)).tag(bytes)
                }
            }
            .accessibilityLabel("Thumbnail cache size limit")
            .accessibilityValue(Self.label(for: limit))
            .onChange(of: model.thumbnailCacheSettingsErrorSequence) {
                if let error = model.thumbnailCacheSettingsError {
                    Announcement.post(error.userMessage)
                }
            }
            Text("With more space, fewer photos have to be loaded from the volume again. With a lower limit, chidori removes the thumbnails you haven't looked at for longest, and makes them again when you need them.")
                .font(.caption)
                .fixedSize(horizontal: false, vertical: true)
            if model.thumbnailCacheProblem == nil, model.isCatalogOpen {
                emptyButton
            }
            if let error = model.thumbnailCacheSettingsError {
                problemText(error.userMessage)
            }
        }
        // Runs whenever the section appears, and again once the catalog is open.
        .task(id: model.isCatalogOpen) { await model.refreshThumbnailSpace() }
    }

    private var emptyButton: some View {
        Button("Empty Cache…") {
            isAskingToEmpty = true
        }
        .disabled(model.isEmptyingThumbnailCache)
        .accessibilityHint("Asks before it removes all thumbnails.")
        .confirmationDialog("Empty the thumbnail cache?", isPresented: $isAskingToEmpty) {
            Button("Empty Cache", role: .destructive) {
                model.emptyThumbnailCache()
            }
            // Otherwise Return would do nothing.
            Button("Cancel", role: .cancel) {}
                .keyboardShortcut(.defaultAction)
        } message: {
            Text("This removes all cached thumbnails from this Mac. chidori makes them again when you look at the photos, which takes longer. Your photos, labels and keywords aren't touched.")
        }
        .modifier(EscapeCancels(isAsking: isAskingToEmpty))
    }

    private func problemText(_ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Image(systemName: "exclamationmark.triangle")
                .accessibilityHidden(true)
            Text(text)
                // Wraps onto more lines instead of being cut off.
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var spaceText: String {
        switch model.thumbnailSpace {
        case .used(let bytes): Self.spaceText(used: bytes, limit: model.thumbnailCacheSettings.capBytes)
        case .removing: "Removing thumbnails…"
        // For a moment, until it is read. The line keeps its height.
        case .notRead, .unreadable: " "
        }
    }

    static func spaceText(used: Int64, limit: Int64, locale: Locale = .current) -> String {
        "\(label(for: used, locale: locale)) of \(label(for: limit, locale: locale)) used"
    }

    /// Counts as the limits do: 1 GB is 1,024 MB.
    static func label(for bytes: Int64, locale: Locale = .current) -> String {
        bytes.formatted(.byteCount(style: .memory, spellsOutZero: false).locale(locale))
    }
}

/// Lets Escape cancel a question whose Cancel button is the default one.
///
/// A button in such a dialog has a single key. With Return for Cancel, macOS leaves none for
/// Escape. So this looks at each key before the dialog gets it, for as long as it is open.
private struct EscapeCancels: ViewModifier {
    let isAsking: Bool
    @State private var monitor: Any?

    func body(content: Content) -> some View {
        content
            .onChange(of: isAsking) {
                stop()
                if isAsking {
                    monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
                        // 53 is Escape. In another window, it isn't meant for the question.
                        guard event.keyCode == 53, let dialog = event.window, dialog.isSheet,
                              let cancel = dialog.defaultButtonCell else {
                            return event
                        }
                        // Not `isAsking = false`, which SwiftUI ignores while the dialog opens.
                        cancel.performClick(nil)
                        return nil
                    }
                }
            }
            .onDisappear(perform: stop)
    }

    private func stop() {
        monitor.map(NSEvent.removeMonitor)
        monitor = nil
    }
}

#if DEBUG
@MainActor
private func previewForm(_ model: AppModel, _ space: ThumbnailSpace) -> some View {
    model.thumbnailSpace = space
    return Form { ThumbnailCacheSettingsView(model: model) }
        .formStyle(.grouped)
        .frame(width: 420)
}

#Preview("Thumbnail cache settings") {
    previewForm(PreviewFixtures.makeModel(), .used(1_288_490_188))
}

#Preview("Thumbnail cache: it can't be used") {
    previewForm(PreviewFixtures.makeModelWithoutThumbnailCache(), .notRead)
}
#endif
