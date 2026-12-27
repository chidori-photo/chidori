# SwiftUI previews

Xcode's canvas renders a SwiftUI view from a `#Preview` macro without running the real app. See Apple's [Adding previews to your interface files](https://developer.apple.com/documentation/xcode/adding-previews-to-your-interface-files) for the Xcode workflow. In chidori:

```swift
#if DEBUG
#Preview("Folder contents") {
    FolderContentsView(
        model: PreviewFixtures.makeModel(),
        snapshot: PreviewFixtures.snapshot
    )
}
#endif
```

- `#Preview("Name") { ... }` is a free-standing Swift macro that expands to preview-registration code; it compiles into debug builds, so `just build` and `just test` type-check every preview. Wrap previews in `#if DEBUG` so release builds contain no preview registration.
- Put synthetic fixtures in `Sources/ChidoriApp/PreviewSupport/` behind `#if DEBUG`: sample folders, media items, metadata, coverage, thumbnails and a preview `AppModel`. Never use a real catalog path, mounted volume, NAS data, standard `UserDefaults` or the default thumbnail cache in a preview.
- A preview must be self-contained: do not call `AppModel.start()`, start `AppModel.work()` or open real services. Provide preloaded `ThumbnailState.loaded` data or no items so no background reads start; prefer previewing stable internal subviews (for example `FolderContentsView`, `LibraryFolderListView`, `LibraryWorkspaceView`) when a parent view owns long-lived tasks.
- Add one named preview per meaningful state a view can render (ready/empty/partial/error/not indexed/stale/labeled) instead of one "everything works" preview. Use `@Previewable @State` only for preview-local interactive state.
- Previews are for visual iteration; behavior, accessibility and state transitions still need the BDD scenarios and Swift Testing/AppKit tests. Keep preview-only helpers in the preview support folder, never in production types.
- Keep UI, `AppModel` and previews in the `ChidoriApp` library target. Putting them back into the executable target breaks Xcode previews unless the executable uses Xcode's debug-dylib layout, which SwiftPM packages do not own.
