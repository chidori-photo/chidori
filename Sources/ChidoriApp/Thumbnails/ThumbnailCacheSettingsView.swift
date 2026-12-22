import SwiftUI

/// Settings pane for the user-set local thumbnail cache cap.
public struct ThumbnailCacheSettingsView: View {
    let model: AppModel

    public init(model: AppModel) {
        self.model = model
    }

    public var body: some View {
        Form {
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
                Text("Thumbnails are cached locally. Older files are removed when the cache exceeds this limit.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if let error = model.thumbnailCacheSettingsError {
                    Text(error.userMessage)
                        .font(.caption)
                        .accessibilityLabel(error.userMessage)
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 420)
    }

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
    ThumbnailCacheSettingsView(model: PreviewFixtures.makeModel())
}
#endif
