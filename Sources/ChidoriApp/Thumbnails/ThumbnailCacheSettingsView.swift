import SwiftUI

/// The part of the Settings window for the user-set local thumbnail cache cap.
struct ThumbnailCacheSettingsView: View {
    let model: AppModel

    var body: some View {
        Section("Thumbnails") {
            Picker(
                "Cache size limit",
                selection: Binding(
                    get: { model.thumbnailCacheSettings.capBytes },
                    set: { bytes in
                        Task { @MainActor in
                            await model.updateThumbnailCacheCap(bytes)
                        }
                    }
                )
            ) {
                ForEach(ThumbnailCacheSettings.presets, id: \.self) { bytes in
                    Text(Self.label(for: bytes)).tag(bytes)
                }
            }
            .accessibilityLabel("Thumbnail cache size limit")
            .accessibilityValue(
                Self.label(for: model.thumbnailCacheSettings.capBytes)
            )
            .onChange(of: model.thumbnailCacheSettingsErrorSequence) {
                if let error = model.thumbnailCacheSettingsError {
                    Announcement.post(error.userMessage)
                }
            }
            Text("Thumbnails are cached locally. Older files are removed when the cache exceeds this limit.")
                .font(.caption)
            if let error = model.thumbnailCacheSettingsError {
                Text(error.userMessage)
                    .font(.caption)
                    .accessibilityLabel(error.userMessage)
            }
        }
        .task(id: model.isCatalogOpen) { await model.refreshThumbnailSpace() }
    }

    static func spaceText(used: Int64, limit: Int64, locale: Locale = .current) -> String { "" }

    static func label(for bytes: Int64) -> String {
        if bytes % ThumbnailCacheSettings.gigabyte == 0 {
            return "\(bytes / ThumbnailCacheSettings.gigabyte) GB"
        }
        if bytes % ThumbnailCacheSettings.megabyte == 0 {
            return "\(bytes / ThumbnailCacheSettings.megabyte) MB"
        }
        return "\(bytes) bytes"
    }
}

#if DEBUG
#Preview("Thumbnail cache settings") {
    Form { ThumbnailCacheSettingsView(model: PreviewFixtures.makeModel()) }
        .formStyle(.grouped)
        .frame(width: 420)
}
#endif
