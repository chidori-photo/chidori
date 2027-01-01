# The app: start, windows and quitting

## AppKit and SwiftUI: who does what in chidori

The project splits UI deliberately:

- **AppKit** handles views that must scale to 3.5M items: `NSCollectionView` for the grid/filmstrip, `NSOutlineView` for the folder tree. AppKit is mature, cell-reusing and fast for this scale.
- **SwiftUI** handles inspector panels and lightweight controls, using `@Observable` view models (`Observation` framework). A SwiftUI view is a value-typed description of UI; its `body` recomputes when observed state changes.
- Future panels embed SwiftUI inside AppKit through `NSHostingView`; the MVVM/observable model stays in the app target.

## Text sizes

`TextRole` (`App/TextRole.swift`) has a name for each kind of text in [DESIGN.md](../../DESIGN.md#typography). SwiftUI's `Font` and AppKit's `NSFont` are different types, so an extension of each has the same function: `.font(.role(.small))` in a SwiftUI view, `field.font = .role(.small)` in an AppKit one. Swift finds `role` without the name of the type, because it knows which one is needed there.

**The text size set in macOS** (System Settings > Accessibility > Display > Text size) doesn't reach chidori. Tried on 2026-12-27 with macOS 27.4 (26D5036l), with a small app that measured its texts while its own process was told that the largest size is set:

| The app | `Text` in SwiftUI | `NSFont.preferredFont` |
|---|---|---|
| Any identifier, as chidori has | the same sizes | the same sizes |
| Any identifier, with `UISupportsDynamicType` in its `Info.plist` | the same sizes | the same sizes |
| An identifier of Apple (`com.apple.…`) with that key | up to three times as large | the same sizes |

So macOS follows the setting only in Apple's apps, and there only SwiftUI's texts grew by themselves. The third row shows that the try works. The setting itself was not changed, and chidori itself not tried. Try again when a new macOS offers the setting to other apps: the lines below photos have fixed heights in `ThumbnailGridMetrics`, and would cut larger text off.

## SwiftUI app shell

The app target now uses SwiftUI's `App` lifecycle:

```swift
// Sources/Chidori/ChidoriApp.swift (executable target Chidori)
import SwiftUI
import ChidoriApp

@main
struct Chidori: App {
    @State private var model = AppModel()
    var body: some Scene {
        Window(AppBuild.current.windowTitle, id: "library") { AppShellView(model: model) }
            .defaultSize(width: 1_440, height: 900)
            .commands { AboutCommands() }
    }
}
```

- `@main` on an `App` type marks the GUI entry point; `Window` creates one main window and `@State` keeps the model alive for the app's lifetime. The executable target `Chidori` contains only this entry point; views, `AppModel`, previews and preview fixtures live in the `ChidoriApp` library target. Xcode previews need a library/framework host rather than an executable target that depends on `ENABLE_DEBUG_DYLIB`.
- `AppModel` is a `@MainActor @Observable` class. SwiftUI re-renders `AppShellView` when `model.phase`, `model.libraryState` or other observed properties change because the view reads them. `@Bindable` is for two-way editing bindings when inspector controls arrive. It connects small parts such as `ThumbnailsInMemory`, and new state goes into such a part ([decision 0028](../decisions/0028-state-in-small-parts.md)). Extensions such as `AppModel+Indexing.swift` hold only code, because Swift stores no properties in them; `didSet` on a property runs after each change, which keeps the open folder among the selected ones; off-main workspace reads live in `LibraryWorkspaceLoader.swift`.
- **What lasts as long as the app belongs to no view:** SwiftUI cancels a `.task` when its window closes. So `LibraryAppDelegate` runs `AppModel.work()` once macOS has started the app: it opens the library and has the loops for due checks and backups. `async let` runs the three side by side, and `await` then waits for all of them. A view starts only what it needs for showing something, such as the keywords of the selected photo.
- **Closing the window** doesn't quit chidori ([decision 0026](../decisions/0026-running-without-a-window.md)): `applicationShouldTerminateAfterLastWindowClosed` answers no. `onDisappear` and `onAppear` of `AppShellView` tell the model (`windowDidClose`, `windowDidOpen`), and `isWindowClosed` is for everyone who has to know. SwiftUI keeps the views of the closed window and shows them again, but promises it nowhere, so what must come back is in the model ([the main window](window.md)).
- **Telling macOS about work:** macOS slows down an app that nobody can see (App Nap). While chidori indexes, checks for changes or backs up, `AppModel.updateWorkActivity` holds an object that says otherwise. It ends by itself when nothing holds it anymore: Swift counts who holds an object and runs its `deinit` at once when nobody does. New work that takes minutes belongs into that function.
- **The icon in the Dock:** `NSDockTile` has no progress bar. An app can give it a view that draws the whole icon, and has to call `display()` for each change; without the view, macOS draws the usual icon. `AppModel.updateDockProgress` tells `DockProgress` about the index job, which decides when the icon changes, and `SystemDockIcon` changes it. Only `AppModel()` has one, so tests and previews leave the Dock alone.
- **News for a closed window:** `onChange` of a closed window runs once it is open again, but not if its views are new, and repeats what something else has said meanwhile. `onNews` compares with the value that was told last, so VoiceOver says at the next opening what failed meanwhile, and says it once. Use it for every new announcement in the main window. What the settings or a menu say about backups goes through `sayAboutBackups`, which also notes it as told.
- `AppModel.start()` runs once. It opens the local catalog on a detached task (`Task.detached`) so disk and migration work do not block the main actor, loads a `LibrarySnapshot` through `GetLibrarySnapshot` and publishes `.noRootFolder` or `.ready(snapshot)`, and then `.ready(AppEnvironment)`. If the catalog can't be opened, it publishes `.failed(AppStartupError)`. An `AsyncStream` tells it from the other thread that the catalog is being upgraded: `yield` sends the news, `for await` receives it, and `finish` ends the loop. After a second, `OpeningView` shows `openingText`.
- `FolderPicker` wraps the native `NSOpenPanel` behind an injectable protocol. `AppModel.addRootFolder()` asks for a folder, resolves it through `FolderLocationResolver` into a `VolumeIdentity` and `RelativePath`, calls `AddRootFolder` on a detached task, and reloads the snapshot. Cancellation leaves the empty state unchanged; typed failures map to plain `RootFolderActionError.userMessage` copy. `chooseFolders(inside:)` opens in the root folder. An `NSOpenSavePanelDelegate` dims folders outside it and shows the reason when one is confirmed; the panel holds its delegate weakly, so `withExtendedLifetime` keeps it until the panel closes. Tests inject a fake picker and resolver.
- `AppEnvironment` is the composition root and the only app file that imports the adapters. It creates `catalog.sqlite` in the build's own folder under `~/Library/Application Support` (`Chidori` for the release, `Chidori Dev` for a development build; `AppBuild` decides) through `FileManager`, opens `CatalogDatabase`, and wires `LocalFileSystem`, `ChidoriImageDecoder`, `SystemVolumeMountResolver`, `FileContentHasher`, `SystemCatalogClock`, `SystemFolderLocationResolver`, `GetLibrarySnapshot`, `ChooseIndexSubtrees` and `CatalogIndexer` to the services used by the UI. Tests inject fake adapters to verify the wiring without touching real volumes.
- **Changes wait for each other,** to photos, to the labels of folders and to smart collections: `afterEarlierChanges` starts a task that first awaits the one before. `makeChange` then runs a closure with an `isolated` parameter, which makes it run in the actor `UndoableChanges`, away from the main thread.
- **Quitting waits for those changes:** macOS asks the app's *delegate*, `LibraryAppDelegate`, before it quits. `@NSApplicationDelegateAdaptor` in `Chidori` makes that object and hands it to SwiftUI. It answers `.terminateLater` while `AppModel.canQuit` finds changes that aren't in the catalog. The app then goes on as usual, tasks and keys included, until `reply(toApplicationShouldTerminate:)`. If a change failed by then or needs an answer, the reply is no, and the window comes back with the message. What only brings the window up to date after a change goes through `unlessQuitting`, so that quitting never waits for the NAS. That function waits with a *continuation*: `withCheckedContinuation` stops a task until something calls `resume`, here the end of the update or the wish to quit. It must be called exactly once.

## Charts

The Statistics window has the app's only charts (`ChidoriApp/Statistics`).

- **Swift Charts** is part of macOS. A `Chart` holds *marks*: `LineMark`, `AreaMark`, `RuleMark` for a straight line, `RectangleMark`. Each gets its place as `.value("Name", number)`, and the chart turns numbers into points.
- **`BarMark` with a number on both axes stands upright,** whatever was meant, because nothing says which axis has the categories. It lies across only if its `y` is a text. The bars of a histogram go from edge to edge and are `RectangleMark`s.
- **The value under the pointer** is drawn by a view of its own in `.chartOverlay`, which gets the place of the plot from a `ChartProxy`. Only that view remembers where the pointer is, so moving it doesn't draw the whole chart again.
- **Labels of a number axis** stand to the right of their lines, and the last one is missing for want of room. `AxisMarks(preset: .aligned)` with `AxisValueLabel(anchor: .top)` puts them below the lines.
- **Rows with a bar are plain SwiftUI:** a `Button` with a name, a `Rectangle` and a number. So a bar can't be beside another name, and `.help`, the pointer and the click belong to the row. A chart would have to work out the row from the place of the pointer.
- **A `ButtonStyle`** makes the look of a button from its label. It can't remember anything itself, so `ParetoRowStyle` has a view inside that knows whether the pointer is over it.
