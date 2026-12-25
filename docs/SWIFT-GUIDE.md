# Swift and AppKit guide for chidori

This guide explains the Swift, AppKit, SwiftUI and framework idioms used in this repository for a maintainer who knows other languages well but is new to Swift and Apple's UI frameworks. It is paired with comments in the code. `GRDBSpike`, `GridSpike` and `ThumbnailSpike` in the examples are the first measurements for M0, which are only in Git's history now ([m0.md](benchmarks/m0.md#measurement-workspace)). When new frameworks or patterns enter the codebase, add a short section here and comments at the first use.

## How a Swift file reads

A Swift file is compiled as one module. Imports come first (`import Foundation`, `import AppKit`). There is no header file and no `package` or `namespace` keyword: a folder of files in one SwiftPM target shares a namespace.

```swift
import Foundation

struct Counter {          // value type: copied when assigned or passed
    var value: Int = 0    // `var` is mutable; `let` is a constant
    mutating func bump() { value += 1 }
}

let counter = Counter()
var mutableCounter = counter
mutableCounter.bump()     // `counter.value` is still 0 (value semantics)
```

- `let` declares a binding that cannot be reassigned; `var` declares one that can. Prefer `let`.
- `struct` and `enum` are value types (copy on assignment, like Python tuples/records or Rust `Copy` values). `class` is a reference type (shared identity, like Python objects). `actor` is a reference type that serializes access to its mutable state.
- Types are `UpperCamelCase`; methods, properties and variables are `lowerCamelCase`.
- Access control: `private` (file/type scope), `internal` (default, whole module), `public` (outside the module). `private(set)` means "readable anywhere, settable only here."
- Type inference is strong: `let count = 0` is an `Int`; write annotations when the compiler needs help, especially for empty collections or numeric conversions.

### Optionals

Swift has no silent `nil`/`None` propagation. An optional is `T?`:

```swift
var name: String? = nil           // either a String or nil
let length = name?.count ?? 0     // optional chaining + nil-coalescing

if let name {                     // unwraps if non-nil
    print(name)
}
guard let name else { return }    // early exit if nil; `name` is non-optional afterwards
```

- Never force-unwrap (`name!`) unless the value is provably present. In production code, use `guard let`, `if let`, or throw an error.
- `try` marks a call that can throw; `try?` turns a thrown error into `nil`; `try!` crashes on error and is not allowed in production code. `throws` marks a function that may throw; `rethrows` means it only throws if its closure argument throws.

### Closures

Functions are values. A closure is `{ ... }`; when it is the last argument it can be written after the call as a **trailing closure**:

```swift
let (value, timing) = Bench.measure("addition") {
    2 + 2
}
```

- `$0` is shorthand for the first closure argument; `[weak self]` or `[unowned self]` breaks reference cycles when a closure is stored by an object it references.
- `@escaping` means a closure is stored or called after the function returns.
- `@Sendable` means a closure can safely cross concurrency boundaries.

### Enums and pattern matching

```swift
enum MediaKind: String, Sendable {
    case photo, video, unsupported
}

switch kind {
case .photo: print("photo")
case .video: print("video")
case .unsupported: print("unsupported")
}
```

Enums can have associated values (like Rust enums); `switch` must be exhaustive.

### Protocols, extensions and generics

A `protocol` is an interface (like a Python `Protocol`/ABC or Rust trait). `extension` adds methods to an existing type, even one from a framework. Generic functions use angle brackets:

```swift
protocol Clock { var now: Date { get } }
extension Date { var isToday: Bool { Calendar.current.isDateInToday(self) } }
func measure<T>(_ body: () throws -> T) rethrows -> T { try body() }
```

The architecture's *ports* (`FileSystem`, `CatalogStore`, `ImageDecoder`, ...) are protocols; adapters are types that conform to them.

### Attributes and macros

- `@main` marks the program entry point; `static func main()` runs it.
- `@MainActor` marks code that must run on the main thread (UI work). The compiler enforces this under Swift 6 concurrency checking.
- `@objc` exposes a method to Objective-C, which AppKit selectors (like `CADisplayLink` callbacks) need.
- `@testable import` exposes internal symbols to a test target.
- Swift Testing uses macros (`@Test`, `#expect`) that look like syntax but expand to test code.
- `#if arch(arm64)` is compile-time conditional compilation, like `cfg` in Rust.
- `#Preview` registers a SwiftUI preview for Xcode's canvas; it is a declaration macro, not a test (see [SwiftUI previews](#swiftui-previews)).

### Strings

String interpolation is `\(value)` inside a string literal. `String(format: "%.2f", value)` uses C `printf` formatting via Foundation when fixed decimal places are wanted for benchmark output.

## Swift concurrency in one page

- **Main actor:** UI work and AppKit callbacks run on the main thread. Mark UI coordinating code `@MainActor`. Never do NAS or slow file I/O on the main actor (system invariant S5).
- **Actors:** an `actor` protects mutable state. Calls from outside are asynchronous and serialized by Swift, but only between `await`s: while one call is suspended, another can run and change the actor's state (*reentrancy*), so check again after an `await` before acting on what you knew. `CatalogIndexer` does this with a `RunToken`, checked right before every catalog write. The production `CatalogIndexer` is an actor because it owns the indexing loop and a mutable `SplitMix64` generator for connection checks; `CatalogWriter` and the future `ThumbnailService` are also actors.
- **async/await:** `async` functions suspend; callers `await` them. `Task { ... }` starts asynchronous work.
- **Sendable:** a type that can safely cross isolation boundaries. Pure value types with Sendable properties conform automatically.
- **Strict checking:** the M0 workspace uses Swift 6 language mode (`swiftLanguageModes: [.v6]`), so concurrency violations are compile errors.
- **Unicode strings:** Swift `String ==` compares Unicode canonically, so NFC `Café` and NFD `Cafe\u{0301}` are equal. When display spelling must be exact (for example, noticing a new spelling or matching a parent path spelling), compare `unicodeScalars` with `elementsEqual`.

The spikes are mostly synchronous command-line benchmarks. `GridSpike` is the exception: AppKit requires a main-thread run loop, so its coordinator is `@MainActor` and its display callback is `@objc`.

`CatalogIndexer.runNextJob()` shows the production pattern: it loads and validates the covered folder tree once, processes a worklist in the order of the folder tree, each folder with everything inside it before the next, adds newly discovered children in their places, checks for cancellation between folders and entries and after every read, calls the blocking ports only through `NASReader`, and on any thrown error or cancellation calls the writer's interrupt operation before rethrowing so the persisted job stays resumable, unless a newer run has taken over. Reads inside a folder run in a `withThrowingTaskGroup` that keeps `NASReader.maxReads` of them going (16; tests that depend on serial call order pass 1) and starts the next one as soon as one ends. Each child returns its `Result` instead of throwing, and results wait until all earlier files are stored, so drafts, IDs and batch flush boundaries match serial indexing. After a file that couldn't be read, no new read starts until the connection check has passed. Throwing out of the group cancels the other children. If the interrupt itself cannot be persisted, it throws `IndexingError.interruptionFailed` instead of hiding that the job may still be running. A job found in `running` when no run is active is treated as an orphan from a killed process: the indexer interrupts it and resumes its scope (so a missing volume leaves it interrupted rather than changing queued or interrupted jobs). A folder listing that reports `FileSystemError.unavailable` maps to `IndexingError.volumeDisconnected`, interrupting the job and leaving already indexed items untouched. After any other listing or decode failure, `requireConnection` runs the connection check of decision 0016 through the `VolumeConnection` port and reports a disconnect if it fails. If it passes, an undecodable file is stored as unsupported, and a bad folder is recorded with its `FolderFailure` and skipped together with everything inside it; five bad folders in a row still interrupt the job. `GetVolumeStatus` uses the same mount-path validation to report whether the root volume currently resolves to an absolute path. Its `FileSystem` calls are synchronous port methods running inside a non-main actor; the system mount resolver only reads `FileManager.default.mountedVolumeURLs` at job start and in connection checks, accepts `smb` remount URLs, strips IPv6 brackets and interface zone suffixes, and compares normalized network identities or local volume UUIDs.

## Swift Package Manager

`Package.swift` is the manifest. Its concepts:

| Manifest term | Meaning |
|---|---|
| `swift-tools-version` | Minimum SwiftPM manifest version |
| `Package(...)` | Package definition |
| `platforms` | Minimum Apple platform versions |
| `products` | Executables/libraries other packages can consume |
| `dependencies` | External packages (GRDB) |
| `targets` | Build units: `.target`, `.executableTarget`, `.testTarget` |
| `swiftLanguageModes` | Swift language version per target (`.v6` here) |
| `Package.resolved` | Pinned dependency versions; commit it |

Commands: `just build`, `just test` and `just run` call `swift build`, `swift test` and `swift run`. Benchmarks add `-c release`; `-c debug` (the default) adds runtime checks and is much slower.

SwiftPM compiles every `.swift` file recursively under `Sources/<Target>` and `Tests/<Target>Tests`, so subfolders organize files without changing targets, imports or `Package.swift`. The production subfolder layout is in [docs/ARCHITECTURE.md](ARCHITECTURE.md#source-layout).

## Testing with Swift Testing

```swift
import Testing
@testable import M0Bench

@Test func environmentReportsValues() {
    let environment = EnvironmentInfo.current
    #expect(environment.processorCount > 0)
}
```

`@Test` marks a test function; `#expect(...)` records a failure without stopping the test. `throws` on a test allows `try`. Production tests will also use BDD scenarios, contract suites for ports and property tests as described in `AGENTS.md` and `docs/ROADMAP.md`.

## AppKit and SwiftUI: who does what in chidori

The project splits UI deliberately:

- **AppKit** handles views that must scale to 3.5M items: `NSCollectionView` for the grid/filmstrip, `NSOutlineView` for the folder tree. AppKit is mature, cell-reusing and fast for this scale.
- **SwiftUI** handles inspector panels and lightweight controls, using `@Observable` view models (`Observation` framework). A SwiftUI view is a value-typed description of UI; its `body` recomputes when observed state changes.
- Future panels embed SwiftUI inside AppKit through `NSHostingView`; the MVVM/observable model stays in the app target.

### AppKit vocabulary used by `GridSpike`

| Type | Role |
|---|---|
| `NSApplication` | The process-wide app object and event loop; `app.run()` does not return until quit |
| `NSWindow` | A top-level window; `makeKeyAndOrderFront` shows it and starts drawing |
| `NSScrollView` | The scroll container; owns a clip view and a document view |
| `NSClipView` | The viewport; `bounds.origin` is the current scroll offset |
| `NSCollectionView` | Reusable-item grid/list view, the AppKit counterpart of `UICollectionView` |
| `NSCollectionViewDataSource` | Your data: section/item counts and the cell for an index path |
| `NSCollectionViewLayout` | Computes content size and item frames; AppKit asks only for visible rectangles |
| `NSCollectionViewItem` | The reusable cell object; `loadView()` builds its view once and cells are recycled |
| `CADisplayLink` | A callback synced to display refresh; here `window.displayLink(target:selector:)` drives scrolling |
| `NSColor` / `CALayer` | Colors and layer-backed drawing; `view.wantsLayer = true` opts into layer backing |

Key ideas in `GridSpike`:

1. **Don't create 3.5M views.** The data source reports 3.5M items; AppKit asks for cells only for the visible rectangle and recycles them as they scroll off.
2. **The custom layout is O(visible), not O(items).** `layoutAttributesForElements(in:)` converts the visible rectangle to row/column ranges and returns only those attributes. `contentSize` is computed from `ceil(itemCount / columns)` without building frames for every item.
3. **Coordinates.** `NSCollectionView` uses points; content height (about 84 million points for 3.5M items at seven columns) fits easily in `CGFloat` (a 64-bit `Double` on Apple silicon).
4. **Display link measurement.** The link fires at the display's refresh rate (120 Hz on ProMotion); each tick moves the clip view by 30 px, lays out visible cells and records main-thread work. Frame interval and dropped frames are measured from the link timestamps.

### SwiftUI app shell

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
- `Commands` types add menu items, and `CommandGroup(replacing:)` swaps out a standard one: `AboutCommands` replaces "About" to pass the version and catalog number to AppKit's standard About panel, and `HelpCommands` replaces the help item with nothing, which leaves the menu with its search field. A released app is a folder, `Chidori.app`, with the executable and an `Info.plist` that names its version and bundle identifier; `scripts/build-app.sh` makes it from the plain executable SwiftPM builds. `CommandMenu` adds a whole menu: `MediaItemCommands` the menus Photo and Keywords, and `LibraryCommands` the Library menu. `CommandGroup(after: .sidebar)` adds to the View menu, as `GridCommands` does. In a menu, a `Toggle` is an item with a check mark. A shortcut belongs to the menu item, never also to the button that does the same, or one key press would have two owners.
- `AppModel` is a `@MainActor @Observable` class. SwiftUI re-renders `AppShellView` when `model.phase`, `model.libraryState` or other observed properties change because the view reads them. `@Bindable` is for two-way editing bindings when inspector controls arrive. Its state lives in `AppModel.swift` and its focused extensions: `AppModel+Onboarding.swift`, `AppModel+Indexing.swift`, `AppModel+Browser.swift`, `AppModel+Commands.swift` and `AppModel+Errors.swift`; `didSet` on a property runs after each change, which keeps the open folder among the selected ones; off-main workspace reads live in `LibraryWorkspaceLoader.swift`.
- `AppModel.start()` runs once. It opens the local catalog on a detached task (`Task.detached`) so disk and migration work do not block the main actor, publishes `.ready(AppEnvironment)` or `.failed(AppStartupError)`, then loads a `LibrarySnapshot` through `GetLibrarySnapshot` and publishes `.noRootFolder` or `.ready(snapshot)`.
- `FolderPicker` wraps the native `NSOpenPanel` behind an injectable protocol. `AppModel.addRootFolder()` asks for a folder, resolves it through `FolderLocationResolver` into a `VolumeIdentity` and `RelativePath`, calls `AddRootFolder` on a detached task, and reloads the snapshot. Cancellation leaves the empty state unchanged; typed failures map to plain `RootFolderActionError.userMessage` copy. `chooseFolders(inside:)` opens in the root folder. An `NSOpenSavePanelDelegate` dims folders outside it and shows the reason when one is confirmed; the panel holds its delegate weakly, so `withExtendedLifetime` keeps it until the panel closes. Tests inject a fake picker and resolver.
- `AppEnvironment` is the composition root and the only app file that imports the adapters. It creates `catalog.sqlite` in the build's own folder under `~/Library/Application Support` (`Chidori` for the release, `Chidori Dev` for a development build; `AppBuild` decides) through `FileManager`, opens `CatalogDatabase`, and wires `LocalFileSystem`, `ChidoriImageDecoder`, `SystemVolumeMountResolver`, `FileContentHasher`, `SystemCatalogClock`, `SystemFolderLocationResolver`, `GetLibrarySnapshot`, `ChooseIndexSubtrees` and `CatalogIndexer` to the services used by the UI. Tests inject fake adapters to verify the wiring without touching real volumes.
- `AppModel.runJob(using:isUsers:queue:)` is the single indexing path; `runIndexing(choose:)` uses it for the user's jobs. The scope choice or subtree registration runs on `Task.detached`, then `CatalogIndexer.runNextJob()` runs as a detached task so network walks and writes never block the main actor. A second `Task { @MainActor }` polls `GetLibrarySnapshot` every `pollInterval` while the job runs, but reads a changed folder list only if the last read is at least `folderListInterval` (5 seconds) ago; `loadGeneration` ensures an older poll cannot overwrite a newer snapshot. `GetLibrarySnapshot` waits at most half a second for the volume's mount path and then uses the last known one (5 seconds if there is none), so a stalled NAS doesn't hold up Pause or browsing. The same poll asks `CatalogIndexer.progress` for the job's folders, photos and videos; the indexer keeps those numbers in memory behind a lock, so asking (`nonisolated`) reads nothing from the catalog and doesn't wait for the actor. When a job completes, its `IndexingReport` stays in `finishedIndexing` until the user dismisses it or starts another job. `cancelIndexing()` sets a cancellation flag before cancelling the job task so a pause clicked while the scope write is still in flight cannot start the job afterwards. `IndexingActionError` maps typed domain, service, filesystem and catalog errors to plain recovery copy.
- `ChooseIndexSubtrees` accepts `FolderLocation` values from the folder picker, validates every selection (same volume, inside the root canonical prefix) before writing anything, creates missing ancestors under the root as `notIndexed` using the root's display spelling, and queues only the selected folders. `IndexScope.planRemaining` leaves already `indexed` folders unchanged so Index Remaining never rewalks completed subtrees; the adapter-facing `IndexScopePlan.validate(for:rootID:folders:)` accepts an unchanged indexed covered folder.
- `LibraryStatus` decides what the window says about the index (how many of the chosen folders are indexed, a missing volume or an unfinished run) and what it offers (Pause, Resume, Abandon or Check Volume Again). While a job runs it counts that job's folders, photos and videos instead of the whole library. `LibraryToolbar` shows its first action as a button and all others in a menu that is always there, so nothing moves. The symbol of the details reads Reduce Motion with `@Environment(\.accessibilityReduceMotion)`, and SwiftUI updates it when the setting changes. The subtitle (`LibrarySummaryText.subtitle`) is a short version; the whole text is in the details, and VoiceOver reads it at their button. Without an active job, `LibraryIndexActions` decides what it suggests: to index the folders selected in the tree while something in them is left to index, else Check for Changes. Actions that may read the whole library ask first. The buttons, the Library menu and the tree's context menu all use `AppModel+Commands.swift`: `canPerform` decides whether an action is enabled and `perform` starts it or asks first.
- `LibraryMessages` holds everything that needs attention, one line each: problems, errors, notices about the open folder and the progress of an order. `Group(subviews:)` resolves a list of views before showing them, which tells whether there are any; without one there is no area at all. The area is a `ScrollView` with a `maxHeight`; `.fixedSize(vertical:)` keeps it as low as its content. SwiftUI moves the keyboard focus to buttons that are out of view without scrolling to them, so a `@FocusState` and a `ScrollViewReader` do that. Escape presses Dismiss, or Cancel while an order is worked out. Errors also post VoiceOver announcements from `AppShellView`.
- `AppModel.selectFolder` runs a non-hashing folder-open rescan after loading cached items for an indexed folder, so external additions appear without blocking the initial display. `AppModel.rescanIndexedFolders()` looks for missing folders that came back and rescans every indexed or stale folder, used by the Check for Changes action and the `runScheduledRescans()` loop that `AppShellView` starts as a `.task`. That loop looks every 5 minutes, off the main actor, whether a check is due. The actor `ChangeChecks` answers that. It remembers how the last check ended, reads the saved time from the catalog and asks `RescanSchedule` in the domain. If no check of all folders is due, only folders with new photos are checked (decision [0017](decisions/0017-folder-states-and-missing-files.md#when-checks-start-by-themselves)). Tests pass their own `pauseBeforeDueCheck` and clock, so they never wait. Folder-open rescans share busy guards with indexing, skip when the volume is unavailable or an index job is running (a paused one doesn't matter), queue the newest request behind an active one, and surface typed errors through `rescanError`. `ChangeChecks` also runs the check, never two at once and never next to other work. `AppModel` shows what it reports (`showCheck`): its status, its message, the coverage and only what `ScheduledRescan.Changes` names; a folder-open rescan passes `loadLibrary` a `BrowserRefresh` (an `OptionSet`, Swift's typed bit mask) with only what its `RescanReport` says changed: the open folder's contents, the folder list, both or nothing. Failed folder-open rescans mark the folder stale without losing cataloged items and refresh everything; failed selection restores both the displayed folder and its contents.
- **A check that makes way** shows how an actor keeps two things apart although each call to it is an `await`, where anything can come in between:
  - **The work runs inside a call.** `await changeChecks.during(.openedFolder) { … }` first ends the rescan that is running, then runs the closure, and lets the check go on afterwards. The actor notes the work before it waits for anything, so no check can read the NAS in between, and nobody can forget to say that the work is over.
  - **The closure stays where the caller is.** `isolation: isolated (any Actor)? = #isolation` is a parameter that the compiler fills in with the caller's actor. So the closure may use the state of `AppModel` without `await`, although the method belongs to another actor.
  - **Look again inside the closure.** Even without a check, `during` waits a moment for the actor, and the user may have opened another folder by then.
  - **Two tasks, one inside the other:** making way cancels only the inner one, Stop Checking the outer one, which cancels both. The outer one starts with `Task.immediate`, which runs up to its first real wait at once. So the inner one exists before anything else can come in.
  - **The status is read, not sent.** Two events from different tasks can arrive in any order. So an event only says that something changed, and `AppModel` then reads `status`, which is never older than the event.
- `AppModel.indexNewChosenFolders(using:)` runs after every rescan and after a job of the user's. If `CatalogIndexer.hasNewChosenFolders()` finds chosen folders that were never completely indexed, it queues an automatic job and runs it like any other. It starts that work in an unstructured `Task { }`, which nobody awaits, so opening a folder or a scheduled rescan ends without waiting for the job. `runJob` sets `isIndexing` before its first `await`; code on the main actor can only interleave at an `await`, so two jobs can't start at once.
- `GetLibraryFolders` builds an iterative depth-first folder tree parent-first (children sorted by canonical path) with depths, validating unique IDs, single root, same-volume direct-child parent links, unique canonical paths and reachability so corrupt trees fail as `invalidStoredData` instead of looping. It leaves out missing folders without items or color labels. `GetFolderContents` reads one folder and its cataloged items sorted by canonical path. `LibraryWorkspaceLoader.load` loads the snapshot and, when needed, rows and selected contents off the main actor. Idle polls re-read only the snapshot; while the selected folder stays `.indexing`, its contents refresh even if aggregate coverage has not changed so batches appear live; a snapshot that differs from `folderListSnapshot`, the one read with the shown list, reloads the folder table but skips contents for an already indexed selected folder. A progress poll can leave that reload for a later one, which still sees the difference. Selection uses its own generation and is published immediately; a failed selection restores the displayed folder and keeps its contents visible behind an error banner, and stale background errors for a newer selection are discarded. Corrupt tree reads propagate to `.failed(.catalogReadFailed)` instead of an empty browser.
- `LibraryWorkspaceView` is a `NavigationSplitView`: `LibraryFolderListView` in the sidebar hosts the shared AppKit outline presentation kit with the state of every folder. `FolderTreeMarks` works out all marks in one backward pass over the folder list when `FolderList` is built, off the main actor. Which folders are being indexed isn't part of the list: `AppModel.indexingMarks` has the marks of the folder being read and those above it, so the next folder changes only their rows. `FolderMark.text` has the words for the tooltip, VoiceOver and the toolbar's subtitle. Several folders can be selected, and `AppModel.selectFolders` keeps the open one open while it is among them. `FolderList.indexAction` turns the selection into one job, which reads only what is left, or everything again if nothing is; `FolderContentsView` shows the messages, the grid with its toolbar and the filmstrip. An unindexed folder is never rendered as an empty indexed folder.
- **Sidebar and toolbar:** `NavigationSplitView` makes the first column a system sidebar with its glass, a button in the toolbar that hides it, and an edge to drag. `.navigationSplitViewColumnWidth(min:ideal:max:)` sets the width it opens with; afterwards it is the user's. If the columns need more than the window has, SwiftUI doesn't shrink them but lets the second one end outside of it, so the smallest widths have to add up. `SidebarCommands` would add Hide Sidebar to the View menu, but its key can't be changed, so `GridCommands` has an item of its own. SwiftUI doesn't say whether the sidebar is hidden. `LibraryPanelsView`, an empty AppKit view, finds the `NSSplitViewController` behind `NavigationSplitView` instead and calls its `toggleSidebar`. It learns about changes through *key-value observing* (`observe(\.isCollapsed)`), with which Objective-C classes tell about a property, as `@Observable` does in Swift. `.navigationTitle`, `.navigationSubtitle` and `.toolbar` on a view inside describe the window's toolbar, and macOS draws it. A sidebar's tree uses `NSOutlineView.style = .sourceList`, and its row height follows the sidebar size in System Settings.
- **The right panel:** a plain column beside the photos (`RightPanel`), not SwiftUI's `.inspector`. That one slides, and when the slide ends it writes the result back to its binding, which undoes a second press of F8. It also keeps its content and its `.task` alive while it is hidden. The smallest window has room for it, so that it never changes the window. `WindowOnScreen` keeps a window on the screen that macOS makes wider when it opens. It knows one by its width, which is then the smallest: a window that was closed with exactly that width also moves onto the screen, and a wider one stays where the user left it. A `List` with `.listStyle(.sidebar)` and `Section(isExpanded:)` gives sections that collapse; underneath it is an `NSOutlineView`, as the folder tree is. `.task(id:)` reads the keywords for each new selection and cancels the call before. A catalog read can't be interrupted, so `readKeywords` waits for the one before and starts only if its own call is still the newest. It reads all keywords only after the user changed some.
- **A long `List`:** SwiftUI makes views only for the rows in view, but goes through all of them whenever the `body` with the `List` runs again. `RightPanel` therefore reads nothing that changes with each photo or letter: what does is read in a `ViewModifier` around the list (`KeywordReading`, `PanelScrolling`) or in the small views inside a row. In the Keyword List, only the marks are drawn again for another photo.
- **The field for adding keywords:** `KeywordTextField` wraps an `NSTextField`, because its delegate gets the arrow keys, Return and Escape by name (`doCommandBy`) while the text keeps the keyboard, and after input methods had their turn. A field that is edited isn't the first responder itself: the window lends it an `NSTextView`, its *field editor* (`currentEditor()`). `KeywordFieldFocus` gives the field the keyboard as soon as the panel is in the window. `KeywordOptionList` and `KeywordPathView` know nothing about the panel, so other lists of keywords can use them. All changes of keywords go through `AppModel.changeKeywords`, which calls `changePhotos`, so that they can be undone.
- **A click on a row of the Keyword List:** a view with `.onTapGesture` gets the clicks that no button in it takes. A button that is off takes none, so the box has an empty gesture of its own. The `NSOutlineView` under SwiftUI's list takes the keyboard itself at the end of each click, so `AppModel.clickOnKeyword` gives it to the field in a `Task`, which runs right after that. Far down the list, the field has no view. `KeywordFieldFocus.takeKeyboard(rowsBelow:)` scrolls to it, which makes one, and back before macOS draws the window. In tests, only an open window hands clicks to SwiftUI's gestures; `ClickOnKeywordsTests` opens one far away from every screen.
- **The context menu of a row:** the `NSOutlineView` under SwiftUI's list opens one menu for each of its rows. With several views in one row, each with its own `.contextMenu`, a right-click on any of them opens that of the first. So every keyword of the panel is a row of its own (`keywordListRow`).
- **`@concurrent`** makes an `async` function run off the main actor even if that calls it, as `PhotosToKeyword.items()` does.
- **`didSet` without `oldValue`:** with `oldValue`, Swift keeps a copy of the old value for each change. `AppModel.selection` can have a million IDs, so its `didSet` does without.
- **Undo and Redo in the Edit menu** are SwiftUI's own items. They ask the window that has the keyboard, and that asks its `UndoManager`. An edited text has one of its own, but if it has nothing to undo, macOS goes on to the window's. `PhotoUndoView`, an empty AppKit view, keeps the window's manager in step with `AppModel.undoMenu`: one entry for Undo and one for Redo, and none while a text is edited. The real history is in `UndoableChanges`. An entry can only become one for Redo by being undone, so the view does that once without changing a photo.
- **Select All in the Edit menu** is SwiftUI's own item too. An item without a target asks the app object, `NSApplication`, which starts at the view with the keyboard: `target(forAction:to:from:)` finds out whether the item is enabled, and `sendAction(_:to:from:)` runs it. `LibraryApplication`, a subclass, answers both for Select All, so that it means the photos wherever the keyboard is. SwiftUI uses it because `Chidori.init` asks for `LibraryApplication.shared` before anything makes a plain `NSApplication`. The item itself can't get a target, because SwiftUI makes a new one whenever the menu changes.
- **Changes to photos wait for each other:** `afterEarlierChanges` starts a task that first awaits the one before. `changePhotos` then runs a closure with an `isolated` parameter, which makes it run in the actor `UndoableChanges`, away from the main thread.
- **Scrolling under toolbars:** the *safe area* is the part of a view that no bar covers. SwiftUI keeps views inside it unless they say `.ignoresSafeArea`: the folder tree does, and the grid does at its lower edge only, for its own toolbar. `NSScrollView` then reads the safe area itself and sets its `contentInsets`: the content reaches under the toolbar, but at the start and the end it stops beside it. So the first position of the folder tree is minus the height of the window's toolbar. The grid ends at that toolbar, because the title there has no background (`ReadableTitle` sets the color of the status), and its first position is 0. A grid that opens at its start hasn't scrolled, so it has noted no place yet. The coordinator's `uncoveredRect` takes the insets off; use it, not `visibleRect`, for everything about what the user sees. macOS keeps the photos in place when the insets change, but not when the width does: a row then holds more or fewer photos. The coordinator notes the topmost photo while the user scrolls and goes back to it (`keepPhotosInView`).
- **The grid's toolbar:** `.safeAreaBar(edge: .bottom)` puts a bar over the lower edge of a view and shrinks the safe area of the views in it. AppKit doesn't hear of that, so `ThumbnailGridView` gets the height as `coveredHeight` and adds it with `additionalSafeAreaInsets`. SwiftUI blurs what scrolls under such a bar only for its own `ScrollView`, so the bar has `.glassEffect()`.
- **Images in menus:** since macOS 27, a menu hides the symbols of its items, as the guidelines ask for plain commands. An image that says something, such as the dot of a color label, has to ask: in SwiftUI with a `Label` in the style `.titleAndIcon`, in AppKit with `preferredImageVisibility`.
- **Accessible names of menus:** VoiceOver takes a menu's name from the picture in its title, and a symbol's own name is something like "sort". So that picture is an `NSImage` with an `accessibilityDescription`; `accessibilityHidden` has no effect there.
- **Views that adapt to the width:** `ViewThatFits` shows the first of its views whose ideal width fits, as for the subfolder in the grid's toolbar. Its choices are different views, so the keyboard can lose the buttons in them when it changes its mind. A message has its buttons beside the text or, in a narrow window, below it; `MessageLayout`, a `Layout` of our own, moves the same buttons there.
- **A toolbar that never moves:** `GridToolbar` measures its width, which is 419 points at the least, with a `GeometryReader`, and `GridToolbarRoom` decides from that, and from whether the order is random, what has room. The place of the color label and of the thumbnail size depends on the width alone. Each control is the same view at every width, only with a shorter title, so it keeps the keyboard. With `ViewThatFits`, a longer name in one place could move the others. `AtMost` in `ShuffleMenu.swift` is a small `Layout`: it asks the menu how wide it would like to be, and gives it that up to a limit.
- **`ToggleStyle`** says how a `Toggle` looks. `SubfolderSwitch` has one of its own, because the system's button style shows that it is on in the accent color. VoiceOver still reads a toggle with its state, which it wouldn't for a plain button.
- **Short windows:** `GeometryReader` tells how much height is left below the messages, and `ThumbnailGridMetrics.largestFilmstripSide` says how large the filmstrip's thumbnails can be while a full row of the grid still fits, at the largest that the default size grows to. If not even the smallest fit, there is no filmstrip. The window's minimum size in `AppShellView` is chosen for one full row without the filmstrip. `SmallestWindowTests` and `LibraryWindowTests` measure all this in a window that is never shown (`HostedApp`). `sceneBridgingOptions` gives that window the title and toolbar that SwiftUI otherwise only passes to windows of its own; `._accessibilityReduceMotion` in the environment fakes Reduce Motion there, because the value without the underscore can't be set; `.environment(\.accessibilityEnabled, true)` makes SwiftUI describe its controls there as it does for VoiceOver, and `describeScrolledContent` those in a `ScrollView`.
- `OutlinePresentation.swift` is the shared outline presentation kit of the folder tree: `OutlineNodeSnapshot<ID>` holds title, optional mark and detail, and children; `OutlineFlatRow` plus `makeTree(from:)` converts parent-linked rows into ordered snapshots safely (missing parents become roots, cycles are omitted) and can reuse the equal parts of an earlier tree; `OutlineRowCellView` is the reusable neutral cell for mark, title and detail, with an accessibility label; `OutlineTreeController<ID>` owns the `NSOutlineView` data source/delegate and changes only what differs between two snapshots, so expansion, selection and the rows in view stay. AppKit deselects rows that a collapsed one hides, so the controller remembers the selection and restores it when they show up again. AppKit asks the menu's delegate (`menuNeedsUpdate`) for the items of a right-click, and `clickedRow` says which row it was. `OutlineTreeView<ID>` is a thin `NSViewRepresentable` host. The kit accepts only presentation snapshots and owns no catalog or domain types. `LibraryFolderOutline.nodes(from:)` adapts folder rows into snapshots. `FolderList` keeps the rows and the nodes built from them. It is immutable and is created in a detached task; `AppModel.folderList` is replaced only when the rows changed, because a view's `body` can run again at any time and must stay cheap.
- **`NSOutlineView` in place:** AppKit identifies rows by object, so each folder keeps one `OutlineNodeBox`. The data source must already have the new children when `insertItems` or `removeItems` is called, one parent at a time, between `beginUpdates()` and `endUpdates()`. A row that lost its last child keeps its triangle until `reloadItem`. Every `reloadItem` lays out all rows in view again, unless several are put between `beginUpdates()` and `endUpdates()`. Collapsing a row also reports its expanded subfolders as collapsed, although they expand again with it. Expanding thousands of rows is fast only from top to bottom.
- **Expanding a folder nobody has listed:** a node with `mayHaveChildren` has a triangle without having children. `OutlineTreeController` calls `onExpand` when the user expands a node, shows “Loading…” in its row until that returns, and collapses the row if it failed and there is nothing to show. AppKit reports every expansion in the same way (`outlineViewItemDidExpand`), so `isApplyingState` tells the user's from the app's own, and of several in one click only the outermost counts. `AppModel.listSubfolders(of:)` does the work and adds what it found to `FolderList` at once. A task of its own then updates the counts, which reads all folders again if any were new, and looks up deleted and returned folders, so the row stops loading before that.
- The root-folder empty state uses native typography and controls, the primary button stays mounted and disabled while busy with an explicit accessibility label and hint, progress indicators have labels, startup error groups combine their children for VoiceOver, root summary text stays as separate elements, and new root-folder errors are posted as VoiceOver announcements. Errors use plain recovery copy instead of raw error descriptions. The shell keeps readable contrast in light and dark appearance; full Library workspace views will follow the same accessibility rules.

### SwiftUI previews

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
- A preview must be self-contained: do not call `AppModel.start()`, start rescan loops or open real services. Set `hasStarted = true` on a fixture model so `AppShellView`'s `.task` is a no-op, and provide preloaded `ThumbnailState.loaded` data or no items so no background reads start; prefer previewing stable internal subviews (for example `FolderContentsView`, `LibraryFolderListView`, `LibraryWorkspaceView`) when a parent view owns long-lived tasks.
- Add one named preview per meaningful state a view can render (ready/empty/partial/error/not indexed/stale/labeled) instead of one "everything works" preview. Use `@Previewable @State` only for preview-local interactive state.
- Previews are for visual iteration; behavior, accessibility and state transitions still need the BDD scenarios and Swift Testing/AppKit tests. Keep preview-only helpers in the preview support folder, never in production types.
- Keep UI, `AppModel` and previews in the `ChidoriApp` library target. Putting them back into the executable target breaks Xcode previews unless the executable uses Xcode's debug-dylib layout, which SwiftPM packages do not own.

- Persisted browser state lives in `BrowserStateStore` as small JSON in `UserDefaults` keyed by the catalog volume identity and root canonical key; corrupt data is discarded on load and preview fixtures and tests use an ephemeral in-memory store. During startup, before the workspace becomes interactive, `AppModel` matches the saved folder by canonical path, validates selected items and scroll anchors against both snapshot membership and their stored canonical keys when available, drops stale pieces silently, and preserves saved state if the initial library read fails transiently. It exposes one-shot `BrowserScrollRestore` tokens to `ThumbnailGridView`; the coordinator retries until the collection view has usable geometry and consumes the token only after the scroll actually lands, then clears it in the model. The grid and filmstrip observe `NSView.boundsDidChangeNotification` on their clip view, report the first visible item plus its offset as a `BrowserScrollAnchor`, and restore scroll by scrolling the clip view to that item's frame minus the saved offset (clamped to collection layout content size). Scroll and selection changes reschedule one debounced save through a `BrowserStateWriter` actor, so rapid scrolling does not write on every tick and saves run off the main actor; closing the window or terminating the app flushes the pending save; the grid and filmstrip own their anchors separately.

## ImageIO, CoreGraphics and UniformTypeIdentifiers

`ThumbnailSpike` uses Apple's image pipeline directly:

```swift
let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary)
let options: [CFString: Any] = [
    kCGImageSourceCreateThumbnailFromImageIfAbsent: true, // reuse embedded thumbnail if present
    kCGImageSourceCreateThumbnailWithTransform: true,      // honor EXIF orientation
    kCGImageSourceThumbnailMaxPixelSize: 512,              // bounding box
    kCGImageSourceShouldCacheImmediately: true,
]
let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
```

- `CGImageSource` reads the container lazily; `CGImage` is the decoded bitmap; `CGImageDestination` writes one (here JPEG via `UTType.jpeg`) into `NSMutableData`.
- Those `CFString`/`CFDictionary` types are toll-free bridged to Foundation `String`/`NSDictionary`; `as CFDictionary` is a bridge cast, not a runtime conversion loop.
- `kCGImageSourceCreateThumbnailFromImageIfAbsent` lets ImageIO use an embedded preview instead of decoding the full image, which matters for RAW/HEIC/JPEG.
- All ImageIO work is blocking C-level work; in production it must run off the main actor inside `ChidoriImaging`.
- The `ThumbnailGenerator` port produces thumbnail JPEG bytes for photos and videos. `ChidoriImageDecoder` implements it: `ImageIOThumbnailGenerator` uses `kCGImageSourceCreateThumbnailFromImageIfAbsent`, `kCGImageSourceCreateThumbnailWithTransform` and `kCGImageSourceThumbnailMaxPixelSize` so embedded previews are reused, EXIF orientation is applied, small images are never upscaled, and output is encoded as baseline JPEG at the spec quality. `FFmpegVideoPosterGenerator` extracts one frame with `-frames:v 1`, bounds each scale axis with `min(max,iw)`/`min(max,ih)` so videos are not upscaled, writes JPEG to stdout (`image2pipe`), and maps process launch failure, timeout, cancellation and bounded-output overflow to typed errors. Unsupported media kinds fail with `ImageDecodingError.unsupported` without touching the file. The port blocks its thread, so only `ThumbnailService` calls it, through a `NASReader`. Canceling a `ReadCancellation` ends ffmpeg.

### Large photos: raw memory and pixels

`ImageIOLargePhotoLoader` reads and decodes the photos for Loupe view:

- **It doesn't give ImageIO a path.** `CGImageSourceCreateWithURL` *maps* the file: it looks like memory, and macOS reads each page from the NAS when the code touches it. Such a read can't be canceled, and if it fails there is no error to catch but a signal (`SIGBUS`) that ends the app. So the loader reads the file with `pread` first and uses `CGImageSourceCreateWithData`.
- **`malloc` instead of `Data(count:)`** saves filling the memory with zeros. `Data(bytesNoCopy:count:deallocator:)` then takes the memory over without copying and frees it later. Only call it when the memory is filled: `Data` keeps up to 14 bytes inside itself, so for those it copies at once and frees the memory immediately. Writing to it afterwards damages other memory, and the app crashes somewhere else.
- **ImageIO doesn't report files that were cut off.** It returns a photo whose rest is gray, and `CGImageSourceGetStatus` says "complete". `ImageFileEnd` looks for the end of the file format itself.
- **`CGContext` with memory of our own** is the way to get pixels in a known format. Drawing into it converts the colors to its color space and brings HDR photos into standard range.
- `LargePhoto` carries plain pixels through the core, because `CGImage` belongs to the adapters. `makeCGImage()` in the app wraps the same bytes again without copying them.
- `MemoryPressureObserver` uses a *dispatch source*, which calls a function on an event from macOS. It stops when nothing holds the source anymore, so `AppEnvironment` keeps it.

## Thumbnail cache keys and eviction

`ChidoriDomain/Thumbnails/ThumbnailCache.swift` holds the pure M2 thumbnail cache rules:

- `ThumbnailSpec.current` is the versioned format spec (baseline JPEG, 512 px longest side, quality 0.8, renderer version 1). Changing any field produces a new cache key instead of overwriting an existing thumbnail.
- `ThumbnailKey.make(spec:volumeID:path:fileSize:modifiedAt:editVersion:)` hashes a canonical, length-delimited description with CryptoKit `SHA256`. Paths contribute `RelativePath.canonicalKey`, so NFC/NFD and case-only variants share one key while a move or a non-case-only rename creates a new one. A key's `relativePath` is `thumbs/<first two hex>/<next two hex>/<full key>.jpg`.
- `ThumbnailCacheEntry` and `ThumbnailCacheBudget` reject malformed sizes, access times and high/low thresholds with typed `CatalogError` cases. The pure LRU rules are `ThumbnailCacheBudget.needsCleanup(totalBytes:alreadyCleaning:)`, which starts cleanup above the high-water mark and runs it to the low-water mark, and `ThumbnailCacheEviction.nextBatch(oldestEntries:totalBytes:budget:)`, which picks at most 64 of the least recently used entries (tie-broken by key hex).
- The cache itself is disposable; only the live catalog is the source of truth, and missing or corrupt thumbnail files are treated as cache misses.
- `LocalThumbnailFileStore` implements sharded file storage under the cache root: it derives path components only from the validated key hex, checks file type and bounded size before reading, writes atomically after creating shard directories, and removes corrupt or oversized files as cache misses.
- `ThumbnailCacheDatabase` is a separate disposable GRDB `DatabaseQueue` (not the catalog), with its own STRICT schema and migrator storing the key, item ID, spec version/format/max pixel/quality bits, renderer version, edit version, size and last access. A one-row table holds the total size; triggers update it in the transaction of each change, so checking the limit reads one row and stays right when another copy of the app shares the cache. `touch` runs in one write transaction, `remove(keys:deletingFile:)` deletes files and rows inside one, writes wait up to 2 seconds for another copy (`busyMode`), `entry(for:)` maps a malformed stored row to `ThumbnailCacheError.invalidStoredData`, and `oldestEntries(limit:)` removes such rows so they can't stop cleanup.
- `SelfRepairingThumbnailCacheIndex` wraps `ThumbnailCacheDatabase` in the app. When a call throws `ThumbnailCacheError.damaged`, it deletes the index, makes a new one and repeats the call, at most once between two starts. It takes a folder and not a file, so it can't be given the catalog. `OpenedThumbnailCache.open(in:)` never throws: without a usable folder, the service gets a cache that keeps nothing. `UncountedThumbnailCleanup` then deletes files that a new index doesn't know, one of the 65,536 folders at a time. It opens each folder relative to the one above it (`openat` with `O_NOFOLLOW`), so a symbolic link can't lead it out of the cache. `LocalThumbnailFileStore` removes single thumbnails the same way.
- `ThumbnailService` is the M2 `actor` coordinating those pieces. `cachedThumbnail(for:)` only looks into the cache, for which the catalog's `MediaItem` is enough. `requestThumbnail(for:priority:)` checks the file store first, rebuilds a missing index row on a hit, removes stale rows on a miss, logs failed cache upkeep instead of hiding a good thumbnail (a file that can't be deleted loses its row anyway, access times are kept for up to 8 batches and tried again, and a new thumbnail that can't be counted isn't kept), batches access-time updates until `accessBatchSize` or `flushAccessUpdates()`, and otherwise joins or creates one in-flight job per cache key. Jobs wait in a visible-before-prefetch queue for one of `maxConcurrentGenerations` slots; joining a queued prefetch job with a visible request promotes it, a waiting job keeps a `CheckedContinuation` that cancellation resumes with `CancellationError`, and a running job is cancelled when its last waiter cancels. The actor itself stays serialized around queue/index state while the generator blocks a thread of the service's own `NASReader`. So a slow still or video never blocks other jobs from starting up to the limit, and a canceled one makes room at once. Invalid or incomplete JPEG bytes fail with `ThumbnailServiceError.invalidThumbnailData` and are never cached; unsupported kinds throw `ImageDecodingError.unsupported` before touching any cache.
- `ThumbnailService` logs with `Logger` from Apple's `os` module; read the messages in Console.app under the subsystem `photo.chidori`. Values put into a log message are hidden unless marked `privacy: .public`. Mark only errors and cache keys (hashes), never paths or file names.
- `ThumbnailRequestBuilder` turns a cataloged `MediaItem` into a `ThumbnailRequest` by resolving its volume through `CatalogStore` and `VolumeMountResolver` (with `MountPathLookup`, so that a stall holds up one thread and not every request), joining the mount path with the display path without URL normalization, and failing with `ThumbnailServiceError.volumeUnavailable` when the volume is unmounted. Only a thumbnail that has to be made needs that, so ask `cachedThumbnail(for:)` first: a cached one must never wait for the NAS. `AppEnvironment.open` wires the service with `LocalThumbnailFileStore` and `SelfRepairingThumbnailCacheIndex` under the build's own folder in `~/Library/Caches` (`Chidori` or `Chidori Dev`, or the injected cache directory in tests); `AppCacheLocation` owns the default cache directory and index file name.
- `ThumbnailGridMetrics` owns the thumbnail slider range (96–320, default 160) and cell footprints: the grid uses `side + 8` by `side + 38` with the side clamped to the range, while the filmstrip uses `side + 8` by `side + 24` with a side from 72 to 144 (`FilmstripSize`), one line of text and no name; the `layout` that a cell gets decides that. `ThumbnailGridLayout` draws the grid's thumbnails a little larger than the size that the user chose, so that they fill each row (`gridRow`); filmstrip cells ignore that size. So only another number of columns looks different, and the menu, the keys and `ThumbnailSizeSlider` all go from one to the next (`AppModel+ThumbnailSize`). `AppModel.thumbnailSize` stays what the user chose while the window is resized. The layout tells the model the width of its rows (`gridWidth`), because the sizes to choose from depend on it. The slider and the two menu items are small views of their own: SwiftUI updates only the views that read a changed property, so resizing the window updates nothing else in the toolbar and the menu. It is a layout of our own, because AppKit's `NSCollectionViewFlowLayout` puts the remaining space into the gaps. All cells have the same size, so it calculates the place of each from its number, and a new width costs the same for any number of photos. AppKit calls `prepare()` after a new width, then asks for the content's size and the cells in view. The thumbnail in a cell follows the cell's width by a constraint. The picture in it stays the same `NSImage`: the thumbnails never get larger than the slider's 320 points, so its 512 pixels suit as before, and nothing is decoded or requested again.
- **The filmstrip and its edge:** `FilmstripLayout` works out the place of each photo from its number and doesn't call `super.prepare()`, because AppKit's flow layout puts the cells at the wrong height while their size and the strip's change together. It is still a subclass of it, because `NSCollectionView` gets wider than its scroll view only for a flow layout that scrolls sideways. `FilmstripEdgeView` lies over the hairline and takes the mouse. It is AppKit's, because a SwiftUI drag starts only after a few points and a SwiftUI view can't be a splitter for VoiceOver. AppKit sends all mouse events until the release to the view that was pressed, but if another window takes over, the release may never come, so losing the keyboard (`didResignKeyNotification`) ends the drag too.
- Folder browsing is paged over an immutable ID snapshot. `GetFolderContentsPage` returns the folder, the complete `MediaIDSnapshot` and the first canonical-order page of `MediaItem` models (default 512 IDs). `GetMediaItems` resolves requested IDs from `CatalogStore.mediaItems(ids:)` (GRDB reads them in 400-ID chunks and validates each row and containing folder), while the fake store derives the same result from its stored items. `AppModel.loadItemsIfNeeded(ids:)` runs that lookup off the main actor and adds only requested IDs to the loaded items; `setFolderContents` and `clearThumbnailState` drop the results of reads for an earlier folder or order. `ThumbnailGridView` and its coordinator render from `snapshot.itemIDs`, showing a Loading placeholder for IDs whose metadata is not yet loaded and asking the model for visible/prefetched missing IDs; `loadItemsIfNeeded` coalesces calls made within 10 ms into one `GetMediaItems` lookup. Failed or vanished IDs move into `unavailableItemIDs` and render an Unavailable tile instead of retrying on every update; explicit refresh clears them. `AppModel.folderSnapshotRevision` advances whenever `setFolderContents` replaces the snapshot, so a same-count reorder re-resolves the coordinator's selected index. While a selected folder is still indexing, live polls skip an unchanged snapshot count. Whenever an open folder is read again (a poll, refresh, rescan or new sort order), `showFolderContents(_:)` adds the new first page to the items already loaded, so selection, thumbnails and scrolled pages survive. The photos in view stay where they were (`PlaceAfterChange`, below). Items kept without being read again count as outdated (`needsReading(_:)`): the selected one is read right away, the others when a cell shows or prefetches them, and `MediaItem.isSameFile(as:)` decides whether the thumbnail has to be replaced. `GetFolderContentsPage` filters page rows to direct children of the folder path. `snapshot.isEmpty` decides whether a folder has items, not the currently loaded page.
- A filter hides items of that snapshot (`Sources/ChidoriApp/Filter/`). `OpenFolderContents.snapshot` is what the grid, the filmstrip, Loupe view and the selection see, `allItems` the order without the filter. So whatever reads the folder again compares with `allItems`, and `showFolderContents` leaves the rest to `showRefreshedFolder`.
- The details of the open folder are in one `LoadedMediaItems`, a class that the model, the grid and the filmstrip share. It finds items by ID and knows nothing about their order: only the snapshot does, so work never grows with the number of loaded items or needs a map of all positions. It holds at most 5,000 items (`loadedItemLimit`). `releaseUnusedItems()` drops those that weren't shown for longest, but never what is visible, selected or loading, even if that is more than the limit. (Of more than 100,000 selected ones, only the active one stays.) A dropped item takes its thumbnail along, because only its details tell whether the file changed. `RecencyList` is the constant-time LRU behind both items and thumbnails.
- **The selection** is one `MediaSelection` in `AppModel`: a set of IDs and the active one. `NSCollectionView`'s own selection stays empty, because it takes about a second to change a million items, has no Shift-click range and forgets where a range began when the app sets it. `ThumbnailCollectionView` overrides `mouseDown` and the messages that AppKit makes of keys and menu items (`moveRightAndModifySelection`, `selectAll`, `cancelOperation`), and the coordinator turns them into changes of the model and marks the cells. The view that was used doesn't scroll, except to show where an arrow key went; the other one goes to a photo that the user made active. `AppModel.updateSelection` runs whenever other contents are shown, so items that are gone always leave the selection.
- **Where the photos are after a change:** only the user moves them. `PlaceAfterChange` decides which photo stays where it was or comes into view. It knows no views, so its tests need none. The coordinator measures what is in view before a change, asks it, and scrolls.
  - **The cause comes from where the change happens.** `AppModel.placeChanges` counts the changes and remembers the last one of each kind: `use` says that there is another order or that the photos of subfolders come or go, and whatever changes the active photo says whether the user did. The grid and the filmstrip update at different times, and several changes can come before one does, so each asks for the strongest cause since its own last update. Another order can also wait there until the filter has found its photos.
  - **After a refresh or a switch of the subfolders,** the active photo keeps its place if it is in view, or else the topmost in the grid and the middle one in the filmstrip. If that one is gone, another one from the view stands in for it. A refresh looks at most 100,000 places from the former one, because it can come several times per second and mustn't search millions of IDs on the main thread each time. If it finds none, the view stays scrolled as far as it is. The user waits for a switch, so that one searches all photos, and takes the nearest one if all in view are gone.
  - **At its start,** a view stays there unless the active photo is in view, so that new photos that come first show. This exception is in one function, `showsNewPhotosAtStart`.
  - **Another order and a new view** go to the active photo. Without one, another order leaves the view scrolled as far as it is, and a new view begins at the start.
  - **In another size or width,** the grid goes to the photo that it noted when the user scrolled last, and the filmstrip keeps the active photo or the middle one.
  - **A noted place** (`BrowserScrollRestore`) replaces all that after a launch, Loupe view or a filter. Its `ReturnCause` says whether the view goes on from there to the active photo.
- **A label for the selection** goes to `UndoableChanges` in two parts: the loaded items as the window shows them, and only the IDs of those that nobody scrolled to. It reads the second part right before writing. The ID is enough to know which photo was meant, because matching never gives an item another photo. If one has left the view or the catalog, the label is refused. After that, the window reads the view again.
- A shared object looks the same to SwiftUI after it changed. `LoadedMediaItems` is `@Observable` but only counts its changes (`changeCount`), and `ThumbnailGridView` stores that number and `thumbnailChangeCount`. SwiftUI compares two numbers instead of all items and thumbnails and then calls `updateNSView`.
- `PlaceholderSymbol` draws each SF Symbol once into a picture that all cells share. A symbol image is a drawing that AppKit repeats for every view and size. The picture is a *template* image: AppKit uses only its shape and fills in the color for the current appearance and contrast. It is small and never scaled.
- `CellCaption` in the grid and `FilmstripCaption` in the filmstrip make the line with the label and the state once per combination, as an `NSAttributedString` with the label's dot as a character. The filmstrip's camera for a video is an `NSTextAttachment`, a picture inside a text. It doesn't get the text's color, so its `NSImage` has a drawing handler, a closure that AppKit calls to draw it for the current appearance. `NSColor`s in such a text are looked up when it is drawn, so they follow light and dark mode. A `CALayer` doesn't do that: it keeps the `cgColor` it got, so `ThumbnailSquareView` sets its colors again in `viewDidChangeEffectiveAppearance`.
- The thumbnail cache cap is a user setting (`ThumbnailCacheSettings`, default 2 GB, five limits from 1 to 64 GB, low-water mark at 75% of the cap) persisted by `ThumbnailCacheSettingsStore` in `UserDefaults` under `thumbnailCacheCapBytes`. Any saved limit from 256 MB to 64 GB stays, and `choices(with:)` adds it to the five. `AppEnvironment.open` creates `ThumbnailService` with the saved limit, and `updateThumbnailCacheCap(_:)` applies and saves changes live through `ThumbnailService.updateBudget(_:)`. That call removes one batch before it returns; a background task in the actor removes the rest, with `Task.yield()` between batches so waiting thumbnail requests run first. While that task runs, new thumbnails leave all removals to it. `emptyCache()` removes everything the same way, and another limit doesn't stop it. The macOS `Settings` scene hosts `ThumbnailCacheSettingsView` in `SettingsView`, whose picker is labeled for VoiceOver and exposes the current limit. It also shows `AppModel.thumbnailSpace`, one number that the index keeps, read when the section appears and once a removal has ended.
- `AppModel` keeps per-item `ThumbnailState` (`loading`, `loaded(DecodedThumbnail)`, `unavailable`) and ignored task/retired-task/request/owner/priority/generation maps, plus a `RecencyList` of loaded thumbnails (configurable, default 512 MiB of decoded pixels / 4096 entries) that releases those not shown for longest, never visible ones. Requests look into the cache first; without a hit, they build the request off the main actor, proceed through `ThumbnailService` with visible/prefetch priorities, ignore stale task completions by generation, skip missing/unsupported items, and clear in-memory state (including selection) when leaving a folder. Each grid/filmstrip view owns requests by UUID so cancelling in one view leaves the other's request alive; a visible upgrade starts a visible waiter that joins and promotes the same service job and retires the old prefetch waiter, which is cancelled when the new waiter finishes or the last owner leaves. Forced refreshes invalidate only changed items and clear transient unavailable states so remounts and rescans preserve unchanged thumbnails and selection. `ThumbnailGridView` is an `NSViewRepresentable` around a recycled `NSCollectionView` used for both the vertical grid and the horizontal selection-mirroring filmstrip: visible cells request visible thumbnails in `itemForRepresentedObjectAt`, and prefetching asks for a band ahead. **A request belongs to a photo, not to its cell,** because `reloadData` takes away all cells at once and hands out others. So nothing is canceled in `didEndDisplaying`: on the next turn, after AppKit has laid out the cells, `updateRequests()` cancels what this view still waits for and no cell shows. AppKit speaks of prefetches by position and forgets them at `reloadData`. So those that are still near the view go on, at most as many on each side as are in view, and the others are canceled. `cancelPrefetchingForItemsAt` never cancels visible ownership, selection mirrors `AppModel.selectedItemID` and scrolls the other view to reveal it, and `dismantleNSView` cancels only this coordinator's requests in one task. Decoded `NSImage`s sit in a separate 64 MiB `NSCache` keyed by item metadata and thumbnail content, cell configuration skips unchanged item/state pairs, selection draws an accent border and exposes selected accessibility state, and every cell exposes its name, kind and state as an accessibility label.

## Shuffling: numbers, `inout` and typed errors

`ChidoriDomain/Shuffle` holds the shuffle strategies of [decision 0019](decisions/0019-shuffle-strategies.md). Start reading at `Shuffle.order(of:by:seed:checkCancellation:)`. It uses some Swift that appears nowhere else yet:

- **`inout`:** `random.shuffle(&itemIDs, in: range, ...)` lends the variable to the function, which changes it in place. The `&` marks this at the call. Arrays are values, so without `inout` the function would work on a copy. While a variable is lent, nothing else may use it; the compiler refuses a closure that tries, which is why some closures get the random numbers as a parameter.
- **`throws(ShuffleError)`** names the only error type a function can throw (*typed throws*), so `catch` knows all cases. Plain `throws` allows any error. `ShuffleFolderTree` uses the typed form. `ShuffleInput` and `Shuffle.order` need the plain one, because they also pass on the error of the caller's cancellation check.
- **Cancellation without concurrency:** the domain takes a closure that throws to stop the work. A task passes `Task.checkCancellation` itself, without calling it: a function can be used wherever a closure of the same type is expected. `@escaping` is needed because the closure is stored in a struct.
- **Enum cases with their own options:** `ShuffleConfiguration.weighted(by:strength:runLimit:)` carries exactly the values that a weighted shuffle has. `case let .weighted(grouping, strength, runLimit)` takes them out again. `Codable` is written by hand, so the JSON names everything and stays readable when cases are added.
- **`case let x?`** matches an optional that has a value: `for case let parent? in parents` skips every `nil`.
- **128-bit products:** `a.multipliedFullWidth(by: b)` returns the upper and lower 64 bits, where `a * b` would crash on overflow. `&+` and `&-` wrap around instead.
- **Arrays instead of objects:** a folder tree is several arrays indexed by the folder's position. A million small objects would each need memory of their own and be slow to visit; arrays are compact and read in order.

## Ordering sessions: requests that overlap

`OrderingSessions` in `ChidoriServices/Shuffle` keeps the order of the open view, shuffled or sorted together with subfolders. Working one out can take a second or more, and meanwhile the user may reshuffle, or a refresh may come. The actor shows how to let the newest request win:

- **`Task { ... }` in an actor** runs its code in the same actor, but later: nothing else happens there until the current call reaches an `await`. So `start` can store the new task in `running` before the task looks at it.
- **`@concurrent`** on an `async` function makes it run on Swift's shared threads, not in the actor that calls it. The actor stays free for other calls while an order is worked out.
- **`task.cancel()`** only sets a mark. The work has to look at it with `Task.checkCancellation()`, which throws `CancellationError`. The reads and the shuffle do so every few thousand photos.
- **`await task.result`** waits for a task and returns its value or its error, without throwing. A new request waits like this for the canceled one to stop. Never write a loop that awaits a finished task until some state changes: that `await` returns at once, so the actor might never get to the change. Here each request updates the state before its task ends.
- **`withTaskCancellationHandler`** passes a cancellation on. A task made with `Task { ... }` is independent, so canceling the caller doesn't cancel it by itself.
- **GRDB's `read` has two forms.** `try await read` interrupts SQLite when the task is canceled, even in the middle of a long search without results, or while SQLite sorts and has no first row yet. `CatalogDatabase+Filter.swift` and `sortedItemIDs(of:by:)` use it. In a function that isn't `async`, `read` keeps going until the code inside it checks.
- **After every `await`, look again:** another call may have changed the actor's state. `Task.checkCancellation()` right after the work is enough here, because whoever replaces or closes a request also cancels its task.
- **No `await` means no interruption.** `start` replaces the seed and the current session one right after the other. Nothing else can run in the actor between them, so no canceled reshuffle leaves a new seed behind.
- **Time comes in as a function,** `now`, which returns a `ContinuousClock.Instant`. That clock only goes forward, unlike the time of day. A test passes a clock of its own and moves it, so it checks a pause of 20 seconds without waiting.
- **An enum for what a session can be:** `OrderingSession.Order` is `.shuffled` with a configuration and seed, or `.sorted` with a sort order. So no sorted session can have a seed, and `switch` makes the compiler ask for both cases.

## Orders that take a while: showing results that come late

`AppModel+Ordering.swift` shows the orders of `OrderingSessions`. The user can do anything while one is worked out, so the model never assumes that a result is still wanted:

- **Nothing changes until the order is there.** `OrderChoice` holds what the user chose: the sort order, the shuffle settings and the switch for subfolders. They and the photos on screen are replaced together, in one step without an `await`. So canceling has nothing to undo, and no view ever sees half of a change.
- **Each request has a number.** After every `await`, the function compares its number with that of the pending request. If a newer one took its place, it returns and leaves everything alone, also when it failed.
- **`Task { ... }.value`** waits for a task without passing on a cancellation. When polling ends, its task is canceled, but an order it happened to wait for goes on.
- **A queue instead of many tasks.** Refreshes run one after the other in a single task (`orderRefreshTask`), and two of the same kind in a row count once. Otherwise each poll during a slow first order would leave a task behind.
- **`@State` with `.sheet(item:)`** shows the settings. The sheet opens when the value is set and closes when it is nil. A new `id` each time makes SwiftUI start with a new draft.

## Shuffle settings: editing a draft

`ChidoriApp/Browser/Shuffle` has a form that changes nothing until the user applies it:

- **A draft is a value.** `ShuffleSettingsDraft` is a struct with all rules for editing, so tests need no window. The view keeps it in `@State`. SwiftUI sets that from the initializer only when the view first appears, so later updates from the app don't overwrite what the user typed.
- **`$draft.strategy`** is a `Binding`: it lets a control read and change one property of the draft.
- **Values in, closures out.** The view gets the presets as a value and reports changes through closures. It doesn't know `AppModel` or `UserDefaults`, so previews and tests can show it with anything.
- **`tag` in a `Picker`** must have exactly the type of the selection. If the selection is optional, write `.tag(id as ID?)`; otherwise the picker shows nothing as selected, without an error.
- **`UserDefaults(suiteName:)` with a file path** keeps settings in that file. The tests use it to stay out of `~/Library`.

## FileManager and filesystem listings

`ChidoriFileSystem/LocalFileSystem.swift` is the read-only M1 filesystem adapter behind the `FileSystem` port:

- `FileManager.default.contentsOfDirectory(at:includingPropertiesForKeys:)` lists one directory's immediate children and prefetches type, size and modification-date resource values during enumeration. On SMB the directory response already carries those attributes, avoiding one synchronous round trip per entry; when a filesystem does not provide a complete prefetched key set the adapter falls back to `attributesOfItem(atPath:)` per entry.
- `FileManager.default.attributesOfItem(atPath:)` returns a dictionary keyed by `FileAttributeKey`. `.type` is a `FileAttributeType` such as `.typeDirectory`, `.typeRegular` or `.typeSymbolicLink`, so symlinks are reported without being followed as directories.
- `entryKind(atPath:)` looks up a single name with POSIX `lstat`, which doesn't follow symlinks. Read `errno` right after a failed call, because the next one can overwrite it.
- The adapter inspects the target path with `attributesOfItem` rather than `fileExists`, because `fileExists` follows symlinks and reports permission errors as a missing path. A symlink path requested as a directory is rejected, and permission failures map to `.permissionDenied`.
- `.modificationDate` is a Foundation `Date`; the adapter converts it to epoch milliseconds (`Int64((date.timeIntervalSince1970 * 1000).rounded())`) so stored values are exact integers.
- Foundation throws `NSError` values in `NSCocoaErrorDomain` or `NSPOSIXErrorDomain`; the adapter unwraps `NSUnderlyingErrorKey` when Cocoa wraps a POSIX failure and maps codes (`ENOENT`, `EACCES`, `ENOTDIR`, `EIO`, `ESTALE`, no-such-file/no-permission) to the typed `FileSystemError` cases instead of leaking Cocoa errors into services. Only `ENOTCONN` and `ETIMEDOUT` become `.unavailable`, a certain disconnect; the connection check judges all others.
- `SystemVolumeConnection` answers the connection check with the mount table and an uncached read.
- These calls block on I/O, and nothing can end a blocked call. They are plain synchronous port methods, so the compiler doesn't notice when one is called directly from `async` code, where it would block Swift's shared thread pool. Always call them through `NASReader` (in `ChidoriServices/NASReads`), as index jobs and rescans do (system invariant S5).
- `NASReader` shows how to call blocking functions from `async` code: each read runs on a `Thread` of its own, and `withCheckedThrowingContinuation` waits for it. The state of the read, protected by a lock, makes sure the continuation is resumed exactly once, with whichever comes first: the result, the 60 s limit, or the cancellation reported by `withTaskCancellationHandler`. A read that was given up stays *stuck* on its thread until macOS ends the call; the number of threads is limited. Work that can end earlier gets a `ReadCancellation`: `LargePhotos` checks it between the parts of a file, thumbnails end ffmpeg with it, and `CatalogIndexer` ends ffprobe.
- `SystemFolderLocationResolver` maps a selected absolute folder path to its containing mounted volume identity and a `RelativePath` relative to that mount. It parses raw Unicode scalars rather than `URL.pathComponents` so display spelling is preserved (Foundation URLs can rewrite NFC to NFD and `/private/...` aliases), compares whole components under the D4 NFC/case-fold rule, chooses the deepest nested mount, rejects the volume root itself and `.`/`..`/NUL input, and maps SMB/local mounts through the same identity rules as `SystemVolumeMountResolver`. Callers pass symlink-resolved paths from the system folder picker.
- `FileContentHasher` computes the lazy quick fingerprint with POSIX `open(..., O_NOFOLLOW | O_NONBLOCK)`, `fstat` and `pread`, rejecting symlinks, FIFOs, sockets and other non-regular files before reading (`O_NONBLOCK` keeps opening a FIFO from hanging). `open`/`fstat`/`pread` retry `EINTR`, and an `fstat` before and one after reading reject a file that doesn't have the size and modification time of the listing (`fileChanged`), because another photo may have taken the name. It reads the whole file when it is at most 192 KiB, or three 64 KiB samples (head, middle, tail) for larger files, hashing them in order with CryptoKit `SHA256`.
- `CatalogIndexer.matchAcrossLibrary` finds moved photos after a rescan. Its loops call `await Task.yield()`: an actor runs nothing else until its current call suspends, so without it, opening a folder would wait for thousands of matches. Another call can run at every `await`, so it then checks whether its run may still write. The user labels photos meanwhile without the indexer, so only the catalog decides whether labels allow a match, in the transaction that makes it (`MediaItem.takingOver(_:)`).

## GRDB and SQLite

Production catalog storage lives in `ChidoriPersistence/Catalog/CatalogDatabase.swift` and its `CatalogDatabase+*.swift` extensions, split by aggregate (folders, volumes, media reads/writes/drafts/decoding, index jobs and schema); `GRDBSpike` is the throwaway benchmark that measured the same query shapes.

- `CatalogDatabase` owns a GRDB `DatabasePool` (a `DatabaseQueue` for in-memory test catalogs) and applies schema migrations. GRDB types stay inside `ChidoriPersistence`, never in the domain or services.
- `DatabaseMigrator` with `registerMigration("v1_chosen_folders") { db in ... }` runs each migration once and records it in GRDB's migrations table, so reopening an existing catalog is idempotent. A schema change adds a new migration that keeps the data; one that a release contains is never edited ([decision 0018](decisions/0018-versions-and-releases.md)).
- Before migrating, `CatalogDatabase` refuses a catalog with migrations this build doesn't know (`DatabaseMigrator.hasBeenSuperseded`) with `CatalogError.unknownMigrations`. It checks a temporary copy, because opening a SQLite file can change it or the files next to it, for example after a crash.
- Migrations use SQLite `STRICT` tables: an `INTEGER` column rejects text/real values instead of silently storing a mixed storage class. `CHECK`, `UNIQUE`, foreign keys and triggers enforce invariants (index-state values, one root folder, cross-volume rejection, details that fit the kind of a file).
- `DatabasePool(path:configuration:)` has one connection for writing and several for reading. It uses SQLite's write-ahead log (WAL), so reads see the last saved state and don't wait for a write in progress. `write { }` wraps a transaction and `read { }` runs a read. Two `read` calls can see different states; put reads that must match into one. Never copy the catalog file while the app is open: the newest changes may still be in `catalog.sqlite-wal`. Use SQLite's backup function, as `just release` does.
- `db.makeStatement(sql:)` prepares SQL once; `statement.execute(arguments:)` binds values with `?` placeholders. The argument array is variadic, including `nil` for SQL `NULL`.
- `Row.fetchAll` / `Int64.fetchAll` materialize query results. `EXPLAIN QUERY PLAN` rows show whether SQLite used an index (`SEARCH ... USING COVERING INDEX`) or scanned.
- Coverage counts use `SELECT index_state, COUNT(*) ... GROUP BY index_state` so progress queries summarize tens of thousands of folders without decoding every folder row. The partial index `idx_folders_chosen` holds only chosen folders that aren't missing, so counting those by state, or finding the ones never completely indexed, reads just the index if the query repeats its `WHERE is_chosen = 1 AND is_missing = 0`.
- `folders` and `media_items` have a nullable `color_label TEXT` column, each with a `CHECK` limited to the five named labels (`red`, `yellow`, `green`, `blue`, `purple`). Reads validate the stored value and map corruption to `CatalogError.invalidStoredData`; `CatalogWriter.setFolderColorLabel` and `setMediaItemColorLabels` update labels in transactions, and label writes preserve user labels across upserts and missing-item adoption. In the app, `ColorLabelText` owns the display names and swatches, `ColorLabelMenu` is the shared accessible menu, and folder rows, the details, the grid's toolbar and recycled grid cells all show the label by name as well as color.
- Keywords are two tables, `keywords` with a parent column and `media_item_keywords` with one row for each link ([decision 0021](decisions/0021-keywords-in-the-catalog.md)). `ON DELETE RESTRICT` refuses to delete an item or keyword that is still linked, so a match hands the keywords over first (`handOverKeywords`). `ON CONFLICT DO NOTHING` skips a link that exists already, and `db.changesCount` then tells whether the statement changed anything. NULL never equals NULL in SQL, also in a unique index, so keywords at the top have an index and a query of their own.
- Smart collections keep their rules as JSON ([decision 0023](decisions/0023-smart-collections.md)). `Codable` is Swift's protocol for such formats, and `StoredRule` says by hand which keys belong to which rule. In SQL, `json_tree` returns one row for each value inside a JSON text. The triggers use it to find which collections the rules name.
- Collection folders and smart collections have unique names in each folder ([decision 0023](decisions/0023-smart-collections.md#7-folders)). An index on an expression, `ifnull(parent_id, 0)`, covers the top level too, although NULL never equals NULL. An index is only about one table, so triggers compare the two. A migration is a Swift function, so it can also do what SQL can't: `giveEachCollectionItsOwnName` compares names as the domain does.
- `SmartCollectionQuery` builds one query from many rules. A subquery with `LIMIT -1` returns everything, but SQLite doesn't merge it into the query around it, so each of its columns is worked out only once. `iif(a AND b, 1, 0)` stops at the first false part. As a plain value, `a AND b` only skips subqueries, and works out all other parts.
- `media_items` stores only names: `display_name` as it is on the NAS and `canonical_name` for comparing and sorting. `decodeMediaItem(_:in:)` builds the path and volume from the item's `Folder`. Reading many items by ID loads each folder once and keeps it in a dictionary.
- The rowid (`id`) is always the last column of a SQLite index, so an index on `(folder_id, canonical_name)` also answers `ORDER BY canonical_name, id` without reading table rows or sorting. There is one such index for each sort order.
- A partial index (`CREATE UNIQUE INDEX ... WHERE is_missing = 0`) holds only some rows. Here it makes a name unique in its folder only among items that aren't missing. An upsert must repeat that condition: `ON CONFLICT (folder_id, canonical_name) WHERE is_missing = 0`.
- `WITH RECURSIVE` walks down the folder tree: it starts with one folder and adds the subfolders of each folder it has found. `UNION` leaves out those already found, so it ends even if damaged folders contain each other; `UNION ALL` wouldn't.
- An index with every column a query needs is a *covering* index: SQLite then never reads the table. `idx_media_items_shuffle` makes reading millions of photos for a shuffle fast. `fetchCursor` returns one row at a time, and `row[0]` reads a number from it without making an object.
- To read a long list in steps, remember the last row instead of counting rows: `WHERE file_size = ? AND (quick_hash, id) > (?, ?) ORDER BY quick_hash, id LIMIT ?` starts right after it in the index. SQLite compares such pairs from left to right, like Swift compares tuples. `db.cachedStatement(sql:)` keeps a prepared statement for queries that run thousands of times.
- A `+` before a column, as in `+folder_id IN (...)`, keeps SQLite from using an index for that condition.
- SQLite normally picks the order in which it reads joined tables. `CROSS JOIN` fixes it to the written order, for example to go through items by ID and look up each one's folder.
- Before SQLite deletes a row, it looks for rows that refer to it through a foreign key. The referenced columns always have an index, because they must be a primary key or unique. The referring columns only have one if we create it; without it, each delete reads the whole table.
- A `CHECK` may compare columns of a row, so `media_items` refuses details that don't fit the kind, such as a photo with a duration.
- `is_missing` and `is_provisional` are 0 or 1. Both flags are validated on read; upserting a file at the path of a missing item clears `is_missing` only if `KnownFile.owner` says it is the same file (same size, and same modification time to the second), and otherwise inserts a new item next to it. `markFolderMissing` marks a folder and everything inside it in one transaction, and `adoptMissingMediaItem` moves a missing item to a new path only if its ID, volume and date added still match, the path is a direct child of the target folder, and no present item has it. `applyRenameMoveAdoptions(markingMissingIDs:adoptions:)` performs missing marks, provisional-row removal and adoptions in one database transaction, so a validation failure leaves none of those changes applied.
- `CatalogIndexer.rescanFolder(_:policy:)` requires an `indexed` folder and a mounted volume, lists the folder, registers new child folders as `notIndexed` (chosen if their parent is), takes over new spellings of known names, leaves unchanged files alone, decodes changed or restored files, marks what is gone missing, and marks the folder `stale` on any failure. Index jobs do the same comparison (`compare(_:with:)`). Being absent from a listing isn't enough to be missing: `confirm(_:in:connection:run:)` looks up each name, between two connection checks. Missing subfolders that are listed again come back and are rescanned too; `rescanScheduledFolders(_:)` looks for the others at the start of a scheduled rescan, and then rescans all indexed folders and `stale` folders that were completely indexed before and have no recorded failure, so a rescan that was cut off is made up for. `RescanPolicy.folderOpen` never calls `ContentHasher` and creates new items as provisional; `.scheduled` hashes new and provisional paths plus existing items lacking fingerprints, then uses `RenameMoveMatcher` to adopt unambiguous one-to-one renames or moves (removing a matched provisional row in the same transaction), resolving provisional rows created by an earlier folder-open or failed hash, including a provisional row that went missing and reappeared. Reindex jobs preserve an existing item's provisional flag so recovering a stale folder does not disable later reconciliation. Hashing errors other than cancellation or volume loss leave that item's fingerprint nil rather than failing the rescan; `IndexingError.staleUpdateFailed` surfaces a failed stale write instead of hiding it.
- Keyset pagination (`WHERE (canonical_name, id) > (?, ?)`) beats a large `OFFSET` because SQLite does not have to count and discard earlier rows.
- SQLite `INTEGER` is signed 64-bit, like Swift's `Int64`. A `UInt64`, such as the bits of a thumbnail's quality, is stored with `Int64(bitPattern:)`, which keeps its bits.
- `ALTER TABLE … DROP COLUMN` keeps the table, its IDs and its `AUTOINCREMENT` count, so nothing has to be copied to a new one. It is refused while an index or a check on the whole table uses the column, so drop those indexes first. The SQLite of macOS doesn't notice triggers and views that use it: look for them yourself. SQLite writes every row again, and the file keeps its size: the pages that became free are used for new rows. The migration `v3_no_random_keys` does this.

## Catalog backups: SQLite's backup function and folder descriptors

- `dbQueue.backup(to:)` runs SQLite's backup function inside one `read` of the pool, so the copy shows one moment while the app goes on writing. A copied page also says that the catalog uses the write-ahead log, so `CatalogDatabase.copyCatalog` switches the copy to `PRAGMA journal_mode = DELETE`. Otherwise opening a backup would create two more files next to it.
- `SystemBackupFileStore` uses C calls such as `openat` and `renameat` instead of `FileManager`. They work relative to a folder that is already open, a *file descriptor*, instead of a path. If the NAS disappears, the open folder still belongs to it and the call fails, while a path could suddenly lead to a folder on the Mac. `O_NOFOLLOW_ANY` refuses a path with a symlink in it, which could lead elsewhere. `defer { close(...) }` closes each descriptor when the function ends.
- C functions report the reason of an error in the global `errno`. Read it right after the call, before anything else can change it.
- `fcntl(file, F_NOCACHE, 1)` keeps data out of the Mac's file cache, but still answers from what is already in there. `msync` with `MS_INVALIDATE` drops that first, so reading a backup back really asks the NAS.
- `clonefile` makes a copy that shares the original's blocks on the disk, in one step and without using space. `SystemICloudCopyStore` uses it, so iCloud never sees half a file. It only works within one volume.
- `URL.resourceValues(forKeys:)` asks macOS about a file. For files in iCloud Drive that includes whether they are uploaded and why not. `FileManager.ubiquityIdentityToken` is nil when iCloud Drive is off.
- `CatalogBackups` is an actor whose `backUp()` sets `isRunning` before its first `await`. Without it, a second backup could start while the first one waits.
- `AppModel.backUpCatalog()` runs the backup in a `Task { }` of its own and awaits its `value`. SwiftUI cancels a `.task` when the window closes, but that doesn't cancel a task it only waits for. The model keeps the task, so that choosing another folder can wait for a running backup too.

## Running external tools with `Process`

`ThumbnailSpike` runs `ffprobe` and `ffmpeg` through Foundation's `Process`:

```swift
let process = Process()
process.executableURL = URL(fileURLWithPath: "/opt/homebrew/bin/ffprobe")
process.arguments = ["-v", "error", "-show_entries", "...", path]
process.standardOutput = Pipe()
try process.run()
let data = pipe.fileHandleForReading.readDataToEndOfFile()
process.waitUntilExit()
```

- Arguments are passed as an array (no shell), so paths with spaces or quotes are safe and no shell injection is possible.
- Reading a pipe before `waitUntilExit()` avoids deadlock when output fills the pipe buffer; for large output, drain stdout and stderr concurrently.
- In production, external processes belong behind a `ChidoriImaging` port/adapter, never on the main actor, with timeout/cancellation and a fallback tile when the binary is missing.
- Production code doesn't use `Process`: one thread can't wait for both pipes and the end of a `Process` together, and readers on a global queue may never start while other work blocks that queue's threads. `ProcessRunner` starts tools with the C function `posix_spawn` and does everything else on the thread that waits: a *kqueue* reports data in both pipes, the end of the process, a cancellation and the time limit to one loop. Another thread only wakes that loop, so cancellation is safe at any time.
- A run succeeds only if the process ended and both pipes were read to their end. Output that isn't complete at the time limit counts as a timeout. Each output has a fixed limit, so untrusted container tags cannot grow memory without bound: a tool that writes more is ended.
- To end a process, the runner sends SIGTERM, then SIGKILL if it hasn't ended after 200 ms. `waitpid` must be called for every process, or it stays behind as a *zombie*. `runBlocking` is for the threads of `NASReader`: a canceled tool ends at once, unless it waits for a stalled NAS. macOS can't end it then, not even after its timeout, so the time limit of `NASReader` applies instead.
- macOS doesn't end an app's processes when the app quits, and nobody would then watch their time limit. So `RunningProcesses` knows them all, and ends them in a function that it gave to `atexit`. AppKit quits with `exit`, which calls such functions; a crash or Force Quit doesn't.
- ImageIO metadata uses `CGImageSourceCopyPropertiesAtIndex` with `kCGImageSourceShouldCache: false`; only pixel dimensions, orientation and EXIF `DateTimeOriginal` are read. EXIF dates are parsed strictly and stored as if the camera's clock showed UTC, because EXIF has no time zone.
- A video that recorded its time only in UTC is converted to local clock time with Foundation's `TimeZone.secondsFromGMT(for:)`, which gives the offset on that date, daylight saving time included. `secondsFromGMT()` without a date gives today's offset, which is wrong for half the year. The time zone is a parameter of `ChidoriImageDecoder` (default `.current`, the Mac's), so tests pass a fixed one ([decision 0002](decisions/0002-video-metadata-backend.md#capture-date)).

## Loupe view: one photo in AppKit inside SwiftUI

- `AppModel.loupe` is nil while the grid is shown. SwiftUI removes the grid then, so there is nothing hidden that keeps loading thumbnails. The way back uses the same scroll anchor as a restart (`BrowserScrollRestore`), which knows the topmost photo and not only a number of points.
- `.task(id:)` starts a task when a view appears and again when `id` changes. It cancels the one before, and also when the view disappears. That is all `LoupeView` needs to load only the photo shown. The photos before and after it have a `.task(id:)` of their own, so a change of theirs doesn't cancel the one that loads the photo.
- SwiftUI runs `body` again for every thumbnail that arrives, so nothing in it may go through the whole folder. `LoupeNeighborSearch` remembers which photos come before and after the one shown until the selection or the order has another revision. It is a class in `@State`: SwiftUI keeps the object, and changing what is in it doesn't build the view again.
- `NSHostingMenu` makes an AppKit menu of SwiftUI's buttons. The context menu of the large photo is one, because AppKit asks its view for it (`menu(for:)`).
- `LoupeLayout` works out the size of the photo from the catalog, before the file is read. So the thumbnail already has the right place.
- `LoupeScrollView` is an `NSScrollView` with one layer that draws the `CGImage`. Its clip view overrides `constrainBoundsRect`, the function AppKit asks where it may scroll to, to keep a small photo in the middle.
- **Animating the zoom:** a *layer* is the picture of a view that the graphics hardware draws. Core Animation can draw it at another place or size for a while without the view knowing. So `LoupeScrollView` gives the photo its new size and scrolls to its new place at once, as without motion. Then it adds a `CABasicAnimation` to the photo's layer that goes from a matrix (`transform`) that puts the photo back where it was to one that changes nothing. Size and place are one value, so they can't get out of step, and macOS draws the steps outside of our process, also while the main thread is busy with the sharp photo.
- **Interrupting it:** everything but the picture is at its end already, so ending an animation early is `removeAnimation(forKey:)` and nothing else. `NSEvent.addLocalMonitorForEvents` lets `LoupeScrollView` see the next key, click or scroll before the app handles it; its closure returns the event, or it would be lost. Resizing, going to another photo, closing the window and turning on Reduce Motion end the animation too. The completion block of a `CATransaction` tells when an animation is gone, also at its own end, and then the monitor is removed. AppKit would otherwise keep it, so an `isolated deinit`, which runs on the main actor, removes it with the view.
- **Another end during the zoom:** the matrix says where the photo is compared to its end. If the photo's size changes meanwhile, because the whole photo arrives or a rescan found another size, the matrix is worked out again from the same start. A layer's animation can't be changed, so a copy takes its place. The copy has the `beginTime` of the first one, so it goes on where that was.
- **`Motion`** has the lengths, the curve and the check for Reduce Motion for all that chidori animates itself. A SwiftUI view that only shows something else with Reduce Motion reads `@Environment(\.accessibilityReduceMotion)` instead, and is updated when the setting changes. A curve says how much of the way is done after how much of the time; `UnitCurve` is SwiftUI's type for it and `CAMediaTimingFunction` Core Animation's. A test replaces `Motion.isReduced`, and it stops a layer's clock with `speed = 0` and sets it with `timeOffset`, so it can look at any moment without waiting. `layer.presentation()` says where the layer is drawn at that moment.
- `KeyboardFrame` draws the frame that shows the keyboard focus. AppKit tells a view about that with `becomeFirstResponder` and `resignFirstResponder`, and about the window in front with notifications. It calls `updateLayer` again when the appearance changes, so a color put into the layer there always fits.
- A *live resize* is the time while the user drags the edge of the window. AppKit reports its start and end, and the photo is only loaded for the last size.
- Keys without ⌘: macOS asks the menu before the focused view. `SelectionMenuItems.ifForPhotos` runs an item only if a `PhotoKeyView` has the keyboard, and hands the key on otherwise. A menu item has one key only, so the second ones (Space, Return, Escape, = and -) are in `performPhotoKey`, which those views call.
- An item of the menu bar can be out of date. SwiftUI runs its `body` after a change, but the `NSMenuItem` gets its title, key and state only when macOS asks the menu's delegate (`menuNeedsUpdate`): always when the menu opens, but not with every key. So an action that depends on what is highlighted looks at the model again, and gives the key to the text if there is nothing for it to do (Delete in the Keywords menu).

## System UI actions: Reveal in Finder and external players

Media item actions are split between off-main resolution and main-actor AppKit calls:

- `ResolveMediaItemAction` (in `ChidoriServices`) reads the catalog item, checks missing/unsupported states, resolves the mounted volume path through a `MountPathLookup` and probes the file (`LocalMediaItemFileProbe`) through a `NASReader`, both of its own. So a stalled NAS ends the command with an error after the time limit. `findFolder(id:)` does the same for a folder of the tree, with the same lookup and reader.
- `AppModel` runs that in a `Task.detached` and keeps the task, one for photos and folders together (`runMediaAction`). When another photo becomes active, a folder is opened, or the library is refreshed or cleared, `mediaActionRevision` changes: its `didSet` cancels the task and lets the next command start. Canceling ends the wait for the file lookup, but not for the volume lookup, which all callers share: the old command goes on waiting for at most 60 s, and its result is dropped. Canceling can also come too late, so the model compares the revision again before it shows or opens the file.
- `SystemMediaItemActionPerformer` (in `ChidoriApp`) receives the resolved absolute path and runs AppKit work on the main actor: `NSWorkspace.activateFileViewerSelecting` for Reveal in Finder, and `NSWorkspace` async `open` with IINA preferred when installed.
- `URL(fileURLWithPath:)` doesn't look like file access, but it asks the disk whether the path is a folder. Always pass `isDirectory:` for a path on the NAS.
- Injected opener closures keep adapter tests free of real windows and installed apps.

## Where to read the code

| File | What it demonstrates |
|---|---|
| `Sources/ChidoriDomain/` | Pure value types grouped by bounded context (`Volumes/`, `Folders/`, `Indexing/`, `Library/`, `Browsing/`, `Annotations/`, `Thumbnails/`, `Paths/`, `Shared/`) and invariant tests (`Rating`, `Label`, `RelativePath`, `VolumeIdentity`, `IndexState`, `MediaKind`) |
| `Sources/ChidoriPersistence/Catalog/CatalogDatabase.swift` + `CatalogDatabase+*.swift` | Production GRDB `CatalogDatabase` core, aggregate extensions, `DatabaseMigrator`, STRICT tables and schema constraints; thumbnail cache index lives under `ThumbnailCache/` |
| `Sources/ChidoriServices/Ports/` + `Catalog/`, `Indexing/`, `Thumbnails/` | Port protocols next to their value types, then catalog use cases, the indexer/rescan actor and thumbnail service |
| `Sources/ChidoriApp/` | Feature subfolders: `App/` lifecycle and composition root, `Onboarding/`, `Browser/`, `Thumbnails/`, `Outline/`, `PreviewSupport/`; library target so previews run in a supported host |
| `Sources/Chidori/ChidoriApp.swift` | Thin executable target with the `@main` SwiftUI scene entry point |
| `Benchmarks/M2Bench/M2Bench.swift` | Production thumbnail pipeline benchmark with concurrency, cache-cap and cancellation measurements (`just bench-m2`) |
| `Sources/ChidoriServices/LargePhotos/LargePhotos.swift` | An actor whose newest call replaces the earlier ones, with loading ahead and a memory limit |
| `Sources/ChidoriDomain/Shuffle/` | Pure algorithms on compact arrays: unbiased random numbers, `inout`, typed throws, cancellation through a closure |
| `Benchmarks/ShuffleBench/ShuffleBench.swift` | Time and peak memory of the shuffle strategies, each in a process of its own (`just bench-shuffle`) |
| `Benchmarks/LoadedItemsBench/LoadedItemsBench.swift` | Main-thread time of the real folder view in a window off the screen, using `@testable import` in a release build (`just bench-loaded-items`) |
| `Sources/ChidoriApp/Browser/AppModel+Ordering.swift` | Showing results that arrive late, or after the user chose something else |
| `Sources/ChidoriServices/Shuffle/OrderingSessions.swift` | An actor in which the newest of several overlapping requests wins |
| `Benchmarks/KeywordBench/` | Adding, removing and counting keywords for 10,000 photos of a made-up catalog, and filtering up to 1,000,000 (`just bench-keywords`) |
| `Benchmarks/SmartCollectionBench/` | Finding the photos of smart collections among 3,500,000 made-up ones (`just bench-smart-collections`) |
| `Benchmarks/MoveMatchingBench/` | Matching moved files among 3,500,000 new photos, and opening a folder meanwhile (`just bench-move-matching`) |
| `Benchmarks/ShuffleSessionBench/` | A shuffled or sorted order from the catalog to the finished order, with up to 3,500,000 made-up photos (`just bench-shuffle-sessions`) |

## Swift glossary

| Term | Meaning |
|---|---|
| `let` / `var` | Immutable / mutable binding |
| `T?` | Optional value (value or `nil`) |
| `guard let` | Early-exit unwrap of an optional |
| `struct` / `class` / `actor` | Value type / reference type / actor-isolated reference type |
| `protocol` | Interface; conforming types implement its requirements |
| `extension` | Add behavior to an existing type |
| `throws` / `rethrows` | Function can throw an error / only if a closure argument throws |
| `try` / `try?` | Call a throwing function / turn a throw into `nil` |
| `@main` | Program entry point |
| `@MainActor` | Isolated to the main thread |
| `@objc` | Exposed to Objective-C selectors |
| `@Sendable` | Safe to pass across concurrency domains |
| `static` | Type-level property or method |
| `init` | Initializer (constructor) |
| `deinit` | Destructor for a class |
| `defer` | Run a block when the current scope exits |
| `private` / `internal` / `public` | Access levels within file/type, module, and outside the module |
