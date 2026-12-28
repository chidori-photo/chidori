# chidori architecture

Target architecture for chidori, exported from the Photo DAM architecture whiteboard on 2026-12-20. It is the source for module boundaries, dependency rules and the ubiquitous-language glossary. Product truth lives in [PRODUCT.md](../PRODUCT.md); schedule and open decisions live in [docs/ROADMAP.md](ROADMAP.md).

## Shape

A lightweight hexagonal (ports and adapters) design with a pure Swift core. Arrows show dependencies and always point inward: the app calls actor-based services, the services use pure domain logic and reach the outside world only through ports, and adapters implement those ports. Each layer is its own SwiftPM module, so the compiler enforces the arrows.

File operations split into a pure planner and an executor, so moves and renames can be property-tested with crash injection on a fake filesystem, and undo is planning the inverse. The catalog is a local SQLite database on the Mac's SSD, never on the NAS. Photo and video originals are never modified.

### Alternatives considered

| Option | For | Against |
|---|---|---|
| Hexagonal + pure core (chosen) | Fake filesystem; fast pure tests | Some protocol plumbing |
| Clean / onion | Same inward rule | Use-case classes, DTO mapping |
| TCA | Testable SwiftUI state | Fights the AppKit grid at 3.5M items |
| VIPER | Strict roles | Built for big iOS teams |
| Event sourcing | Full history | Heavy; the move journal covers it |

## Layers and components

Milestone tags refer to [docs/ROADMAP.md](ROADMAP.md); components for later releases are shown so the boundaries are right from the start.

### App target — AppKit + SwiftUI

| Component | Responsibility |
|---|---|
| Grid and filmstrip | `NSCollectionView` over an ID snapshot; recycled cells, thumbnail size slider. `PlaceAfterChange`, which knows no views, decides which photos stay where they are after a change, and `ScrollLimits` how far the grid may be scrolled |
| Folder tree, list of collections | AppKit outline presentation kit (`OutlineTreeView`, `OutlineTreeController`, `OutlineRowCellView`, `OutlineNodeSnapshot`) over stable-ID presentation snapshots. Every node says which symbol its row has; what the symbols, marks and labels mean stays with whoever makes the nodes |
| Keyword List | A SwiftUI `List` of its own in the lower half of the right panel, so that no row above moves its rows (`PanelDivision`); `KeywordListState` works them out from `KeywordTree`, and has apart from them the marks for the selection and the photo counts |
| Inspector panels | SwiftUI with `@Observable` view models; Lightroom-style single Library workspace |

`AppModel` is the one model of the window. It connects small parts, each of which owns its state and rules and knows neither `AppModel` nor another part (decision [0028](decisions/0028-state-in-small-parts.md)).

The app calls services and renders domain values. It owns no SQL, no NAS access and no file operations beyond the services. The composition root in the app target is the only place that wires concrete adapters to ports.

### Services — imperative shell, Swift actors

| Service | Responsibility | Milestone |
|---|---|---|
| `CatalogWriter` | The single SQL writer; serializes catalog mutations | M1 |
| `FileOperations` | Plan, journal, execute, commit moves and renames; undo is planning the inverse | 0.5 |
| `Indexer` | Add root folder, index scope, initial and resumable indexing, rescan, quick content hash | M1 |
| `ChangeChecks` | Runs one check for changes at a time. One of chosen folders goes before all others, and each makes way for opened folders and index jobs and goes on afterwards. Remembers how the last one ended and what it has left, decides which check is due, and starts it (decision [0017](decisions/0017-folder-states-and-missing-files.md#when-checks-start-by-themselves)) | M1 |
| `OrderingSessions` | The order of the open view if it is shuffled (decision [0019](decisions/0019-shuffle-strategies.md)) or sorted together with subfolders (decision [0022](decisions/0022-photos-in-subfolders.md)) or as a smart collection (decision [0023](decisions/0023-smart-collections.md)): starting, reshuffling, refreshing and canceling | M3 |
| `UndoableChanges` | Changes the labels, ratings and keywords of photos, and undoes and redoes that (decision [0021](decisions/0021-keywords-in-the-catalog.md#4-undo)) | Keywords |
| `Thumbnails` | On-demand generation, visible cells first, prefetch, cancellation, size-capped cache | M2 |
| `LargePhotos` | The photo Loupe view shows, decoded as large as the view or with every pixel, and its neighbors ahead. Keeps the last few decoded photos within a memory limit | Keywords |
| `CatalogBackups` | Copies the catalog to the NAS and to iCloud Drive, each if it is switched on, once a day or on request, checks what arrived on the NAS and keeps the five newest and the one with the most labels, ratings and keywords. Says how far a running backup is, to whoever asks. Finds the newest one for restoring, also if the catalog can't be opened. Checks the catalog itself for damage after each launch (decision [0014](decisions/0014-backup-schedule-and-retention.md)) | M3 |
| `Editing` | Automatic fixes, crop, rotate and flip stored non-destructively | 0.7 |

### Domain — pure, no I/O

No file access, no SQL, no network, no AppKit/SwiftUI, no ambient clock or randomness. Time and randomness enter through ports or explicit parameters.

| Component | Responsibility | Milestone |
|---|---|---|
| Keyword tree and cycle checks | Nested keywords; prevent cycles when moving or merging | Keywords |
| `PhotoCount` | Whether anything is known about what a folder holds, and the photo counts of all folders, added up over their subfolders | 0.2 |
| `KeywordPhotoCount` | How many photos have each keyword or one inside it, each photo once | 0.2 |
| `UndoHistory` | Which changes to labels, ratings and keywords can be undone and redone, in memory only | Keywords |
| `MatchHistory` | Which labels, ratings and keywords came to a photo through a match, so that undo leaves them | Keywords |
| `UndoRule` | What an undo or redo gives back, and which photos it leaves out and why, for labels, ratings and keywords. The catalog reads, asks it and writes, all in one transaction | Keywords |
| `RuleTree`, `CollectionUses` | The rules of a smart collection, checked, and which collections use which others without loops; persistence stores them (decision [0023](decisions/0023-smart-collections.md)) | 0.2 |
| `CollectionTree` | Which collection folders and smart collections are inside which folder, which names are taken there, and what deleting a folder deletes (decision [0023](decisions/0023-smart-collections.md#7-folders)) | 0.2 |
| Move/rename planner | Pure plan for same-volume moves, renames, collisions, case-only and Unicode cases | 0.5 |
| Journal state machine | Legal states and transitions for crash-safe execution and undo | 0.5 |
| `ConnectionCheck` | Which file a connection check reads next, and what the answers mean (decision [0016](decisions/0016-nas-connection-checks.md)). `ConnectionChecker` in the services runs it | M1 |
| SplitMix64 | Random numbers from a seed, so that an order can be made again | M3 |
| Cache eviction policy | High/low threshold LRU decisions for the thumbnail disk cache | M2 |
| Automatic fixes | Works out the values of Auto White Balance, Auto Levels, Auto Contrast and Auto Colors from a sample of a photo's pixels, within the limits in `AutomaticFixLimits` | 0.7 |

### Ports — protocols

| Port | Purpose | Real adapter |
|---|---|---|
| `FileSystem` | Directory walking, stat, hashing, rename/move; fakeable for crash tests | `FileManager` and `rename()` |
| `FolderLocationResolver` | Maps a selected folder path to a volume identity and volume-relative path | `SystemFolderLocationResolver` |
| `CatalogStore` | Named catalog reads and writes; no SQL leaks to the core | GRDB + SQLite (WAL) |
| `KeywordCatalog` | Reads all keywords as a tree, how many of the selected photos have each and how many files can't get any, and how many keywords and photos deleting or moving one affects. `CatalogWriter` changes them | GRDB + SQLite (WAL) |
| `FilterCatalog` | Finds the items of a population that match a filter | GRDB + SQLite (WAL) |
| `PhotoCountCatalog` | Counts the photos and videos directly in each folder, for all folders at once, and those of all keywords | GRDB + SQLite (WAL) |
| `LabelNameCatalog` | Reads the user's names for the color labels. `CatalogWriter` changes them | GRDB + SQLite (WAL) |
| `SmartCollectionCatalog` | Reads smart collections and their folders, and finds the items of a collection. `CatalogWriter` changes collections and folders | GRDB + SQLite (WAL) |
| `ShuffleCatalog` | Reads a whole population for an ordering session, as numbers for a shuffle or as sorted IDs | GRDB + SQLite (WAL) |
| `ImageDecoder` | Technical image metadata and video metadata via ImageIO/ffprobe | ImageIO; ffprobe |
| `ThumbnailGenerator` | Thumbnail JPEG bytes for stills and videos at the versioned spec | `ChidoriImageDecoder` with ImageIO stills and ffmpeg video poster frames |
| `ThumbnailDecoder` | Turns a thumbnail's JPEG into pixels, upright and in Display P3 | `ImageIOLargePhotoLoader` |
| `LargePhotoLoader` | Reads a photo file completely, then decodes it upright, in Display P3 and standard range | `ImageIOLargePhotoLoader` |
| `Renderer` | Rendered previews with edits applied | Core Image; `AutomaticFixRenderer` |
| `VolumeConnection` | A volume's current mount and an uncached read of a known file, for the connection check (decision [0016](decisions/0016-nas-connection-checks.md)) | `SystemVolumeConnection` |
| `CatalogCopier` | A checked copy of the open catalog in one file | GRDB + SQLite's backup function |
| `BackupFileStore` | The temporary copy on the Mac and the files in the backup folder on the NAS | `SystemBackupFileStore` |
| `ICloudCopyStore` | chidori's folder in iCloud Drive, and what macOS has uploaded from it | `SystemICloudCopyStore` |
| `CatalogBackupSettingsStore` | The backup folder, whether it and iCloud copies are on, when the last backup and iCloud copy were made and how long that took, also sending the backup and reading it back, and whether there was ever a library | `UserDefaults`, in the app target |
| `SlowFolderStore` | The [slow folders](#glossary) of the unfinished index job | `UserDefaults`, in the app target |
| `VolumeMonitor` | Reports that macOS mounted or unmounted a volume, as a hint to look at the volume status again (decision [0016](decisions/0016-nas-connection-checks.md)) | `SystemVolumeMonitor` |
| `WorkActivity` | Tells macOS that chidori is at work, so that it isn't slowed down while nobody can see it (decision [0026](decisions/0026-running-without-a-window.md)) | `SystemWorkActivity`, in the app target |
| `DockIcon` | The bar on the app's icon in the Dock while an index job runs (decision [0026](decisions/0026-running-without-a-window.md)). In the app target, because it is only about how something looks | `SystemDockIcon`, in the app target |
| `Clock` (`CatalogClock`) | Current time for date-added, backups, cache access times and tests, and the time the Mac was awake for measuring how long something takes | System clocks; fake clock in tests |

### Adapters — real implementations

| Adapter | Implements |
|---|---|
| GRDB + SQLite (WAL) | `CatalogStore`, `KeywordCatalog`, `FilterCatalog`, `PhotoCountCatalog`, `SmartCollectionCatalog`, `LabelNameCatalog`, `ShuffleCatalog`, `CatalogCopier` / the persistence side of `CatalogWriter` |
| `FileManager` and `rename()` | `FileSystem` |
| `SystemFolderLocationResolver` | `FolderLocationResolver` using mounted-volume identities |
| ImageIO | `ImageDecoder` and `ThumbnailGenerator` for stills. `PartlyReadPhoto` gives it the bytes and reads only those parts of a file that it looks at ([measurements](benchmarks/original-reads.md)) |
| `ImageIOLargePhotoLoader` | `LargePhotoLoader` and `ThumbnailDecoder`; reads the file itself and gives ImageIO the bytes, so that a read can be canceled and a disconnect is an error ([measurements](benchmarks/large-photos.md)) |
| ffprobe/ffmpeg | Video metadata and poster frames in `ChidoriImaging` (decision [0002](decisions/0002-video-metadata-backend.md)) |
| Core Image | `Renderer`, for cropping, rotating and flipping |
| `AutomaticFixRenderer` | The part of `Renderer` for the automatic fixes: takes the sample and applies the values to a decoded photo in Display P3 and standard range. Own arithmetic instead of Core Image's filters, which can change with macOS. No service uses it yet |
| `SystemVolumeConnection` | `VolumeConnection` using the mount table and `F_NOCACHE` reads |
| `SystemBackupFileStore` | `BackupFileStore`; each call checks that it reaches the NAS and not a folder left at its mount path |
| `SystemICloudCopyStore` | `ICloudCopyStore`; the folder is an ordinary one on the Mac, which macOS uploads |
| `SystemVolumeMonitor` | `VolumeMonitor` using the mount notifications of `NSWorkspace` |
| `SystemWorkActivity` | `WorkActivity` using `ProcessInfo.beginActivity`; the Mac may still go to sleep |
| `SystemDockIcon` | `DockIcon` using `NSDockTile`, with a view that draws the icon and the bar |
| In-memory fakes for tests | Every port, including a fake filesystem with crash injection and a fake clock |

## SwiftPM module map

The roadmap's five modules plus the app target map to the whiteboard layers as follows:

| Layer in whiteboard | SwiftPM module | Contains |
|---|---|---|
| Domain | `ChidoriDomain` | Pure rules and value types; no I/O, no async, no clock or randomness |
| Services + Ports | `ChidoriServices` | Use cases, actor services and the port protocols they call |
| Adapters: persistence | `ChidoriPersistence` | GRDB schema, migrations, `CatalogStore` implementation, named queries |
| Adapters: filesystem | `ChidoriFileSystem` | `FileManager`, hashing, volume monitor, `rename()` |
| Adapters: imaging | `ChidoriImaging` | ImageIO, video metadata/poster backend, Core Image |
| App | `ChidoriApp` library + `Chidori` executable | AppKit/SwiftUI views, `AppModel`, composition root, previews and preview fixtures live in the `ChidoriApp` library target; the `Chidori` executable owns only the `@main` SwiftUI scene entry point so Xcode previews run in a supported library host |
| Release tool | `CatalogNumber` executable | Prints the catalog number of `ChidoriPersistence` for `just release`, so the script never has to start the app |
| Takeover from LightCraft | `LightCraftTakeover` library and its programs `ReadLightCraft` and `TakeOverFromLightCraft` in `Tools/LightCraftTakeover/` | Reads a LightCraft library from a clone, or refuses it, and takes over its keywords, labels of photos and folders, rejected photos, dates of import and smart collections once ([#470](https://github.com/chidori-photo/chidori/issues/470)). Each smart collection is compared with LightCraft's own rules, and refused or listed if it finds other photos. It writes only to a copy of the catalog, which a script that shares no code with it checks before it can be put in place ([how](../Tools/LightCraftTakeover/README.md)). Not part of the app or a release, and deleted once it was used |
| Clean names on the NAS | `CleanNames` library and its program `CleanNamesInCatalog` in `Tools/CleanNames/` | Gives files and folders on the NAS clean names once, with a Python program that runs there, and a copy of the catalog the same names ([#970](https://github.com/chidori-photo/chidori/issues/970)). Another script, which shares no code with it, checks the copy before it can be put in place ([how](../Tools/CleanNames/README.md)). It uses the copying and placing of `LightCraftTakeover`. Not part of the app or a release, and deleted once it was used |

Ports are protocols in `ChidoriServices`; the whiteboard draws them as a separate conceptual box, not a separate SwiftPM module. The `Chidori*` prefix matches the app name (decision [0006](decisions/0006-swiftpm-module-names.md)).


### Source layout

SwiftPM compiles every `.swift` file under a target directory recursively, so subfolders organize code without changing targets, imports or `Package.swift`. Folders follow the bounded contexts and hexagonal boundaries rather than file types alone:

| Target | Subfolders |
|---|---|
| `Sources/ChidoriDomain/` | `Shared/` (cross-context helpers), `Paths/`, `Volumes/`, `Folders/`, `Indexing/`, `Library/`, `Browsing/`, `Shuffle/`, `Annotations/`, `Collections/`, `Backups/`, `Editing/`, `Thumbnails/`; `CatalogError.swift` sits at the target root |
| `Sources/ChidoriServices/` | `Ports/` for protocols and port value types, `NASReads/` for `NASReader`, `UserWaits` and `ConnectionChecker`, then use-case folders `Catalog/`, `Indexing/` (`CatalogIndexer`, rescans and `ChangeChecks`), `Backups/`, `LargePhotos/`, `Shuffle/` and `Thumbnails/` |
| `Sources/ChidoriPersistence/` | `Catalog/` for `CatalogDatabase.swift` and its `CatalogDatabase+*.swift` aggregate extensions; `ThumbnailCache/` for the disposable cache database |
| `Sources/ChidoriFileSystem/` | `Backups/`, `Files/`, `Hashing/`, `Resolvers/`, `Thumbnails/` |
| `Sources/ChidoriImaging/` | `Decoding/`, `Editing/`, `Files/` (reading originals), `LargePhotos/`, `Metadata/`, `Thumbnails/`, `Process/` |
| `Sources/ChidoriApp/` | `App/` (lifecycle, `AppModel`, composition root, shell), `Backups/`, `Onboarding/`, `Browser/`, `Collections/`, `Filter/`, `Keywords/`, `LargePhotos/`, `Loupe/`, `Ratings/`, `Thumbnails/`, `Outline/`, `Undo/`, `PreviewSupport/` |
| `Sources/Chidori/` | Thin `@main` executable scene entry point that wires the `ChidoriApp` library views and model |
| `Sources/CatalogNumber/` | Executable for `just release` that prints the catalog number |
| `Tests/` | Mirrors the same module and bounded-context folders, with shared test doubles in `Support/`. `CatalogDefaults/` is a module for tests and benchmarks: simple answers for small catalog stores; test names carry the BDD scenario tags |

`features/` stays organized by user-facing area in Given/When/Then form. New code goes in the folder of the bounded context or adapter capability that owns the rule; create a new subfolder only when it represents a real context or capability boundary.

## Dependency rules

- The app library (`ChidoriApp`) depends on services and domain value types. Only the composition root imports concrete adapters. The `Chidori` executable depends only on `ChidoriApp` and owns no behavior or preview code.
- Services depend on `ChidoriDomain` and port protocols. They never import GRDB, ImageIO, Core Image, AppKit or SwiftUI.
- `ChidoriDomain` imports only the Swift standard library, Foundation where it is pure value logic, and CryptoKit for deterministic hashing. No I/O, no SQL, no async, no ambient clock or randomness.
- Adapters depend on port protocols and domain value types. Adapters never depend on each other.
- What a port requires has no default in the app, so an adapter without one of its functions doesn't compile. Defaults for fakes belong to the tests.
- Foreign models (GRDB rows, `CGImage`, `NSImage`, Core Image types, AppKit/SwiftUI views) stay behind the adapter that owns them. Parse NAS paths, filenames, EXIF, video metadata and file sizes into domain types once, where they enter.
- The core returns typed errors and codes, never user-facing sentences. Copy is produced at the presentation layer.
- `CatalogWriter` is the only write path into SQLite. Writes are serialized; reads use named queries through `CatalogStore` and never reach around the port.

## Concurrency and threading

- Swift 6 strict concurrency from the start; actors for shared mutable services (`CatalogWriter`, `Indexer`, `ChangeChecks`, `OrderingSessions`, `UndoableChanges`, `Thumbnails`, `LargePhotos`, `FileOperations`, `Editing`). The domain stays pure and synchronous.
- The main actor is reserved for UI. No NAS or slow file I/O runs on the main thread; NAS stalls and disconnects are detected and shown without hanging the interface.
- `NASReader` runs every NAS call of index jobs and rescans on threads of its own, never on Swift's shared pool: mount lookups, listings, lookups of single names, metadata, fingerprints and the connection check. While `UserWaits` says that the user waits for a thumbnail in view or for the photo in Loupe view, and for 200 ms after that, that reader starts nothing new, except one read at a time that has made way for 2 seconds. It allows 16 reads at once, of which a check for changes uses 8, gives up after 60 s or when the job is paused, and limits the stuck reads this leaves behind (decision [0016](decisions/0016-nas-connection-checks.md)). The volume status shown in the app has an instance of its own and uses the last known answer while a lookup is slow. Folders expanded in the tree have one too, with 4 reads at once: so they never wait for indexing, and leave the NAS free for thumbnails. Catalog backups have one as well, at a low priority; they send the catalog in parts, so that the time limit applies to each part. Thumbnails have one with 8 reads at once and 16 threads. Their mount lookups share one more thread and use the last known answer too. Reveal in Finder and Open in External Player have one with 1 lookup at once and 4 threads, and a separate mount lookup of the same kind.
- `CatalogIndexer.readFingerprints(ofItems:)` reads the fingerprints of photos that just got a label or keywords, one at a time beside index jobs and rescans. `UndoableChanges` names these photos to a function that it is given at its start, and the composition root connects that to the indexer, so neither service knows the other. It needs no `RunToken`, because the catalog compares the item in the transaction that saves the fingerprint (decision [0017](decisions/0017-folder-states-and-missing-files.md#fingerprints-for-labeled-and-keyworded-photos)).
- `LargePhotos` loads one photo at a time: first the one the user asked for, then the next and the previous one. Asking for another photo drops whatever isn't needed anymore. Other neighbors for the same photo never end its read. It has a `NASReader` of its own with four threads, so neither indexing nor a stalled thumbnail holds it up, and holding an arrow key during a stall leaves at most four reads behind. Decoding has threads of its own too, two at most. After an error that could also come from an outage it runs the connection check. macOS tells the app when memory is short, and the decoded photos are freed.
- `Thumbnails` prioritizes visible cells, prefetches a band ahead, cancels work for photos that no view shows anymore, but not while a refresh gives them other cells, and shares in-flight jobs for the same item and edit version. It looks into the cache before anything asks where the NAS is mounted, so cached thumbnails appear at once during an outage too. A canceled thumbnail gives its place back at once, even while a stalled NAS still blocks its read, and up to 8 such reads leave room for 16 new ones. Its `NASReader` has the only queue: whenever a thread is free, it asks which thumbnail has been in view for longest. ffmpeg is ended, and a photo isn't read any further; ImageIO can't be ended, so its late result is dropped. After an error that could also come from an outage, `AppModel` runs the connection check, and repeats it every 30 seconds until it passes, or at once when the volume is back. Then the thumbnails that failed meanwhile load when a view shows them, a few at a time as always, and the open folder is checked if it couldn't be when it was opened. If the first check passes, the photo itself is the reason, and only the user or a check for changes makes it load again.
- `ThumbnailDecoding` decodes thumbnails completely before the main thread gets them: four at once, those first that are visible when the next one is chosen, and none that nobody waits for anymore. A cached file that can't be decoded is removed and made again once (D18). `ThumbnailsInMemory`, a part of `AppModel`, keeps the decoded pictures, up to 512 MB for the grid, the filmstrip and Loupe view together, and frees those out of view when macOS says that memory is short. A cell lets go of its picture when it goes out of view, or that would free nothing.
- `Indexer` works only within an explicit index scope (the whole root or selected folders), keeps 16 metadata reads going inside each folder, and 8 reads in a check, while catalog writes stay serialized and in the order of the listing (`readTogether`), inserts in batches, keeps partial results browsable while indexing continues, and supports cancellation, resume and abandoning. A folder that can't be read is recorded with the reason and skipped, unless the connection check shows a disconnect (decisions [0016](decisions/0016-nas-connection-checks.md) and [0017](decisions/0017-folder-states-and-missing-files.md)). Unselected folders are not walked or indexed, but expanding one in the tree lists its direct subfolders (below); uncovered counts and results are marked as partial (decision [0015](decisions/0015-index-scope.md)). `ChooseIndexSubtrees` registers picked folders inside the root (creating missing ancestors as `notIndexed`) and queues only the selected subtrees; `IndexScope.planRemaining` queues only `notIndexed` and `stale` folders so Index Remaining never rewalks already indexed subtrees. `GetLibraryFolders` and `GetFolderContents` feed the shell's folder list and partial-result browser, which labels `notIndexed`, `stale` and `indexing` folders explicitly instead of showing them as empty indexed folders.
- `ListSubfolders` lists a folder that the user expands in the tree, at any time and next to a running index job or rescan. It only adds folders as `notIndexed` and never takes the run of the `Indexer` away. New spellings and folders that were deleted or came back are looked up and stored afterwards by the `Indexer` itself, and only while nothing else runs; otherwise the next expansion or the job does it. A job indexes subfolders that were added this way if it hasn't listed their folder yet. Those inside a chosen folder that it has passed already wait like any new folder. Collapsing the folder doesn't stop the listing, so expanding it again never starts a second one (decision [0017](decisions/0017-folder-states-and-missing-files.md), section 6).
- NAS concurrency is a measured choice, not an assumption: 16 metadata reads at once ([index-reads.md](benchmarks/index-reads.md)) and 8 fingerprints ([fingerprint-reads.md](benchmarks/fingerprint-reads.md)) were fastest. Folders are listed one after the other so far, although 4 at once are faster ([#1005](https://github.com/chidori-photo/chidori/issues/1005)).
- The thumbnail cache stays under the user-set size cap with LRU eviction between high and low thresholds and batched access-time updates. The user can also empty it. A damaged or lost index is replaced without asking, and files it doesn't know are deleted in the background (decision [0010](decisions/0010-thumbnail-storage.md)).

## Data and media rules

- Catalog lives on the Mac's local SSD, never on the NAS. Thumbnails and caches are local; the NAS holds originals.
- SMB volumes are identified by a normalized SMB server + share key, independent of username and mount path; mount path, `f_fsid` and `volumeIdentifier` are session data only, and a server/share rename requires manual relinking (decision [0013](decisions/0013-volume-identity-on-smb.md)).
- Paths keep original display spelling plus an NFC + case-fold comparison key unique per volume; extension matching is case-insensitive; two names in one folder that differ only by case or Unicode form are one path and shown as a name conflict (decisions [0007](decisions/0007-path-and-keyword-normalization.md) and [0017](decisions/0017-folder-states-and-missing-files.md)).
- Each indexed regular non-junk file is a media item with a kind: photo, video or unsupported. Hidden files and folders, whose names start with a dot, and other OS/NAS junk (`@eaDir`, `#recycle`, `Thumbs.db`, `lost+found`) are never indexed. Symlinks and other non-regular entries are skipped. See [decision 0001](decisions/0001-media-handling.md).
- Indexing is scoped: a folder is `notIndexed`, `indexing`, `indexed` or `stale`; only indexed scope is walked or added to the catalog, unindexed folders remain visible as Not indexed, and counts/search treat incomplete coverage as partial (decision [0015](decisions/0015-index-scope.md)).
- Thumbnails live in a disposable sharded file cache with a separate cache index database, JPEG at 512 px longest side, and immutable versioned keys (decisions [0010](decisions/0010-thumbnail-storage.md)–[0012](decisions/0012-thumbnail-cache-invalidation.md)).
- Photo files are never modified; no XMP sidecars, Finder tags or extended attributes are written. Only technical metadata may be read (photo EXIF: capture date, dimensions, orientation; video container: duration, dimensions, codec, capture date).
- File moves and renames come with 0.5 and 0.6, and only through plan, journal, execute, commit. Moves and renames stay on the same volume; undo is planning the inverse.

## Domain model

The bounded contexts and aggregates that own the domain invariants. Components for later releases are included so the model is right from the start.

| Bounded context | Aggregates / value objects | Milestone |
|---|---|---|
| Volumes and roots | `Volume`, `RootFolder` | M1 |
| Folder tree | `Folder`, `RelativePath`, `IndexState` | M1 |
| Library | `MediaItem`, `MediaIDSnapshot`, `MediaSelection`, `MediaKind`, `TechnicalMetadata`, `ContentFingerprint`, `ThumbnailSpec`, `ThumbnailKey`, `ThumbnailCacheEntry`, `ThumbnailCacheBudget` | M1/M2 |
| Labeling | `Label`, `LabelNames`, `Rating`, `Keyword`, `KeywordTree`, `UndoHistory`, labels of items and folders, keyword links of items | M3, Keywords, Ratings |
| Browsing order | `FolderSortOrder`, `StoredSortOrder`, `PhotoSource`, `Population`, `MediaFilter`, `ShuffleConfiguration`, `ShuffleSeed`, `OrderingSession` | M1/M3 |
| File operations | `OperationPlan`, `PlannedMove`, `JournalEntry`, journal state machine | 0.5 |
| Collections | `Collection`, `SmartCollection`, `RuleTree`, `CollectionUses`, `CollectionTree` | 0.2 |
| Editing | `Edit`, `EditVersion`, `AutomaticFixSwitches`, `AutomaticFixValues`, `PhotoSample` | 0.7 |

Invariants live on the aggregate or domain service that owns them, are enforced in `ChidoriDomain`, and are never left to views, persistence or filesystem adapters. Adapters enforce storage and transport constraints; the pure core rejects states that break a domain invariant. Persistence adds constraints that match the domain rules but never owns a rule the domain does not state.

## Domain invariants

Each invariant names its owner and how it is proven. When a value domain is still open (see [docs/ROADMAP.md](ROADMAP.md), Decisions → Open), the invariant states the structure and the decision supplies the exact values.

| ID | Invariant | Owner | Enforced / proven by |
|---|---|---|---|
| D1 | Every folder and media item belongs to exactly one root folder and one volume. | `RootFolder` / `Volume` | Every folder except the root requires a parent on the same volume, and every item requires a folder, which gives it its volume; the domain rejects unowned items; persistence constraints plus tests. |
| D2 | A catalog has exactly one root folder; adding a second root folder is rejected. | `RootFolder` | Single-root constraint plus factory test (decision [0003](decisions/0003-single-root-folder.md)). |
| D3 | The folder hierarchy is acyclic; every non-root folder has exactly one parent; a move or rename cannot target the folder itself or a descendant. | `Folder` tree / move planner | Tree value type and planner guards; property tests (0.5). |
| D4 | Display paths keep their original spelling; the canonical comparison key is NFC plus locale-independent case folding, and it is unique per volume for folders and for media items that aren't missing. Folders store their paths; an item stores only its name, and takes the volume and the rest of the path from its folder. Case-only and Unicode collisions are explicit conflicts, never silently merged: when a folder holds two such names, one is used and the other is recorded and shown (decision [0017](decisions/0017-folder-states-and-missing-files.md)). A single name that is spelled differently than in the catalog is the same path: the item's name, or the paths of the folder and all folders below it, take over the new spelling in one transaction, and nothing else changes. | `RelativePath` / `MediaItem` path | Path value object and canonical-key tests (NFD/NFC, CJK, emoji, case-only); `ListedPath` tests for choosing a name; contract suites against fake and GRDB adapters and indexer tests for new spellings; decision [0007](decisions/0007-path-and-keyword-normalization.md). |
| D5 | Each indexed regular non-junk file is one media item with a stable ID, exactly one current folder and a kind of photo, video or unsupported; symlinks and other non-regular entries are never media items. A file confirmed missing by an index job or a rescan keeps its item with `isMissing` rather than being deleted; a missing folder takes everything inside it along and is kept too. Nothing is saved as present inside a missing folder: it has to be found again first. A missing item comes back only for a file with the same size and modification time (to the second) as its own, or through matching (D17). If it has a label or keywords, the fingerprint must not say otherwise, and is read if there is a doubt. An item with a label or keywords also goes missing when another photo takes its place, and that one gets a new item ([decision 0017, section 8](decisions/0017-folder-states-and-missing-files.md#8-an-item-stands-for-one-photo)). An item without them takes over the new file, unless that has the same size and time but another fingerprint: then it is removed, and the new photo gets an item too. It is also removed if a missing item comes back to its place. | `MediaItem` | `Indexer` parses entries into `MediaItem`; `MediaKind` enum; adapter filters junk and non-regular entries; `Folder.checkContentsCanBePresent`, which the catalog asks in the transaction of each such write; rescan/missing-state tests. |
| D6 | A media item stores only technical metadata (photo: capture date, dimensions, orientation; video: duration, dimensions, codec, capture date); no user metadata is imported. | `MediaItem` / `TechnicalMetadata` | Whitelisted metadata type in `ChidoriDomain`; parser tests; supports S2. |
| D7 | A media item's kind, current path, missing state and technical metadata change only through indexing/rescan, validated adoption of a missing item, or a journaled file operation. | `MediaItem` | `CatalogWriter` commands are the only mutation path; adoption preserves ID, volume and date added; no direct mutation from views. |
| D8 | A folder or media item has at most one color label, from the default named set of five — red, yellow, green, blue, purple. Folders and media items share the same set. Labels are user data: rescans, upserts and missing-item adoption preserve them; clearing removes the label. A label can have a name of the user's own, and no two labels are called the same, nor by the word for another one's color. | Item/folder annotations | Optional `Label` enum over the five named colors; nullable `color_label` columns with CHECK constraints and read-time validation; `CatalogWriter` label writes with fake/GRDB contract tests; app menu, tree, details and grid accessibility tests; `LabelNames` can't hold equal names, and `label_names` has CHECK and UNIQUE constraints; decisions [0004](decisions/0004-labels-ratings-keywords.md) and [0027](decisions/0027-own-names-for-color-labels.md). |
| D9 | A photo or video is unrated, is rejected, or has one to five stars, never two of these. Rejected isn't a number, so no comparison of stars includes it. Folders have no rating, and nobody can give an unsupported file one. Two different ratings are never merged. | Item annotations | `Rating` can't hold anything else; `rating` column with a CHECK constraint from -1 to 5 and validation when it is read; `CatalogWriter.setMediaItemRatings` with fake/GRDB contract tests; decision [0025](decisions/0025-ratings-and-rejected-photos.md). |
| D10 | The keyword hierarchy is a forest: no cycles, no keyword can be moved under itself or a descendant. Keywords under the same parent have different names, compared as NFC plus case-fold and without joiners (U+200C, U+200D) and variation selectors; the same name may appear under different parents. Keywords are identified by ID, never by name alone. A name has something visible in it and holds none of `,` `;` `<` and `>`. Of the characters nobody can see, it holds only joiners, variation selectors and tag characters. | `KeywordTree`, `KeywordName` | `KeywordName` can't hold another name, and `KeywordTree` refuses equal names under one parent and cycles, in a whole tree and for one move or new name; the catalog asks it inside the transaction. In SQLite, a parent column with unique names per parent, a trigger against cycles; ID-keyed operations; domain and constraint tests; decisions [0004](decisions/0004-labels-ratings-keywords.md), [0007](decisions/0007-path-and-keyword-normalization.md) and [0021](decisions/0021-keywords-in-the-catalog.md). |
| D11 | Links between items and keywords are unique; folders have none. An item stores only the keywords it was given: their parents are implied, so finding a parent finds it. The user can add keywords to photos and videos, but not to unsupported files; those that such a file already has stay. A new keyword and its links are written together or not at all. Only the one-time takeover from LightCraft creates keywords without photos (`createKeywords`), all of them or none ([#470](https://github.com/chidori-photo/chidori/issues/470)). Deleting a keyword also deletes those nested in it and all their links, and merging rewires links to the target without duplicates, each in one transaction. An item or keyword that still has links can't be deleted. | `KeywordTree` / catalog | Primary key and `RESTRICT` foreign keys; one `CatalogWriter` transaction for each change; contract tests for `PhotoKeywords`; decision [0021](decisions/0021-keywords-in-the-catalog.md). |
| D12 | The random order of a population follows from the ID of its folder or smart collection, its item IDs, groups, configuration, seed and algorithm version alone, so the same ones give the same order across restarts. The whole app has one seed for all folders. Each folder is shuffled with one made from it and the folder's ID, so folders with equally many photos have different patterns. A smart collection has a seed of its own kind, so it never has the pattern of the folder with the same ID. Only a reshuffle or an entered seed replaces the app's, once an order with the new one is complete; no order is stored per item. | `Shuffle`, `OrderingSession`; `OrderingSessions` for the seed | Golden orders and generated cases in the shuffle tests; `OrderingSessionTests` for the pattern of each folder; `OrderingSessionsTests` and `OverlappingSessionsTests` for one seed in all folders, after a restart and when requests overlap; `ShuffleSettingsStoreTests` for the saved one; decision [0019](decisions/0019-shuffle-strategies.md), which replaced [0008](decisions/0008-random-order.md). |
| D13 | Every move or rename is described by one operation plan on one volume and preflights collisions; undo is planning the inverse. | Move/rename planner | Pure planner and property tests; the filesystem adapter rejects cross-volume operations. |
| D14 | No disk move or rename executes without a journal entry, and journal entries only follow legal state transitions; crash recovery leaves catalog and disk in a consistent, explained state. | Journal state machine / `FileOperations` | State machine plus crash-injection property tests on the fake filesystem (0.5). |
| D15 | A smart collection holds a valid rule tree over defined criteria: no empty group, at most 10 levels and 200 rules. It never uses itself, neither directly nor through others, and one that others use can't be deleted. Rules that can't be read are an error and never left out. Membership is computed, never edited directly. | `RuleTree`, `CollectionUses` / catalog | `RuleTree` can't hold an invalid tree; the transaction that saves the rules and a trigger refuse loops; foreign keys; contract tests, a test with the stored text of every rule, and random rules compared with a simple evaluation (decision [0023](decisions/0023-smart-collections.md)). |
| D16 | An edit belongs to one media item, is non-destructive, increments its edit version on every change or reset, and reset yields the identity edit; originals never change. | `Edit` / `EditVersion` | Edit value type and version handling; before/after tests (0.7). |
| D17 | Duplicates are distinct media items; a content fingerprint is nullable and non-unique, preserved on missing items and cleared when the file of a present item changes size or modification time (to the second). An item without a label or keywords also loses it when a twin of it takes the photo that it seemed to have. A fingerprint is saved only if the file had the listed size and time before and after it was read. Rename/move auto-matching happens only for an unambiguous one-to-one fingerprint match, and, if a label, rating or keyword would move, only if a lookup right before it confirms that the missing photo isn't back in its old place; otherwise duplicate-content items stay missing and new paths become new items. Every newly created item, and every one that took over another file, is provisional until it has a fingerprint and was compared across the whole library. Index jobs and folder-open rescans hash only the files that may have replaced a photo with a label or keywords. Scheduled rescans also read such photos again that have a twin, because a listing doesn't show when twins change places ([decision 0017](decisions/0017-folder-states-and-missing-files.md#twins)). A photo without a fingerprint gets one in the background right after it got a label or keywords. One with a twin that had neither before is read once more then, unless it was undo or redo. Scheduled rescans backfill the others, such photos first, and then match in one transaction per move (the missing item takes over the path, keeps its ID, label, keywords and date added, gets the keywords of the provisional item too, and that one is removed). Two different labels are never merged, and then neither are the items. Labels and keywords stay with the content they were given to: an item with any takes over a changed file only if the fingerprint is the same, and otherwise goes missing with them. The one exception is a twin that got its first label or keyword and wasn't read since: that is for the photo in the file, so the item takes that photo. Only the catalog decides about them, from its own rows and in the transaction that changes them. It changes them only on items that still have the place, size and time that the window shows, and refuses the change for all if one doesn't ([decision 0021](decisions/0021-keywords-in-the-catalog.md)). | `ContentFingerprint` / indexer matcher | Matching, label and keyword tests, one of them with random changes; adoption/restore/rescan/atomic reconciliation contract tests; decisions [0009](decisions/0009-quick-content-hash.md), [0017](decisions/0017-folder-states-and-missing-files.md) and [0021](decisions/0021-keywords-in-the-catalog.md). |
| D18 | A thumbnail cache entry is immutable and keyed by spec version, format, max pixel size, quality, volume ID, normalized path, file size, mtime and edit version. It is served only for the item it was made for, because twins that swap places also swap keys. A thumbnail is kept only if its file still has the size and time in the catalog after it was read, and only then is its entry marked as checked. A missing item gets only a checked entry that names it, and never removes another's. It is removed when an item takes the twin that is really in its place. A miss or corrupt file is regenerated, never served; the cache is disposable and never in the catalog or its backups. | `ThumbnailKey` / `Thumbnails` | Cache-key tests, atomic-write and corruption-recovery tests; decisions [0010](decisions/0010-thumbnail-storage.md)–[0012](decisions/0012-thumbnail-cache-invalidation.md). |
| D19 | Every folder has an index state of `notIndexed`, `indexing`, `indexed` or `stale`, changing only by legal transitions (`notIndexed → indexing`; `indexing → indexed`, `stale` or `notIndexed`; `indexed → indexing` or `stale`; `stale → indexing` or `indexed`). Marking a folder stale only follows those transitions (`indexed`/`indexing → stale`). Why a folder failed, when it was last checked and whether it is missing are stored separately from its state, but only a `notIndexed` or `stale` folder can have failed or be missing, and the root folder is never missing. An `indexed` folder always has the time of its last check; a stored one without it is read as `stale`, so that the next job that covers it, or an automatic one if it is chosen, indexes it again. Media items are created only by the `Indexer` while a folder is in scope, and an unindexed folder is never presented as an empty indexed folder. Only chosen folders are indexed: those in a scope the user queued, also if they were missing then, and folders found inside them later, which inherit the mark (`isChosen`). Abandoning a job takes the mark from its folders that were never completely indexed. Automatic indexing uses an ordinary index job, marked `isAutomatic`: it covers only chosen folders that were never completely indexed and aren't missing, failed or inside such a folder, it waits for any other active job, and a job the user queues replaces it while it is queued or interrupted. A rescan requires a folder that was completely indexed before, isn't missing and isn't waiting for the active job, registers new child folders as `notIndexed`, makes the folder `indexed` when it succeeds, and marks it `stale` only when the folder itself fails, not after a disconnect or a stop, without deleting items. At most one index job is active (`queued`, `running` or `interrupted`); its persisted explicit scope is the only source of covered folders, interrupting returns covered folders that are still `indexing` to `notIndexed` if they were never completely indexed and have no items, or else to `stale`; resuming returns covered folders to `indexing` except those that are `indexed`, failed or inside a failed folder; missing folders are never covered; and completion requires that no covered folder is still `indexing`. | `Folder` / `IndexJob` / `Indexer` | Index-state and job-transition tests; scope/plan coverage and transaction tests; rescan service tests; contract suites against fake and GRDB adapters; coverage-label tests for counts/search; decisions [0015](decisions/0015-index-scope.md) and [0017](decisions/0017-folder-states-and-missing-files.md), built in the sub-issues of #102. |
| D20 | Collection folders hold smart collections and other collection folders, never photos, and rules never name one. No folder is inside itself, neither directly nor through others. Everything directly in one folder has different names, collections and folders together, compared like those of keywords (D10) in the form stored with each name, also if something else made the name itself unreadable; so has everything at the top level. Deleting a folder deletes everything in it in one transaction, or nothing: while a collection outside uses one inside, or if there is more or less in it than the user agreed to. | `CollectionTree`, `CollectionName` / catalog | `CollectionTree` can't hold a loop and checks every new name and place, for the real catalog and the fake. In SQLite, a trigger against loops, unique names for each table, triggers that compare the two, and `RESTRICT` foreign keys; contract tests with random changes (decision [0023](decisions/0023-smart-collections.md#7-folders)). |

## System invariants

System invariants span layers and are enforced by services, adapters and tests together. They come from the product's [anti-references and design principles](../PRODUCT.md) and remain non-negotiable.

| ID | Invariant | Enforced / proven by |
|---|---|---|
| S1 | Originals are read-only: never change the contents, dates, permissions or extended attributes (Finder tags among them) of any photo or video file, nor its [status time](#glossary) on the NAS; never leave another file beside them, such as an XMP sidecar; never copy or move files on import. | The adapters that read the library have no function that writes there. `OriginalsStayUnchangedTests` compares all this, and the list of files, on a local disk before and after indexing, a check for changes, thumbnails, Loupe view, labels, ratings, keywords, a match of a moved photo and a backup. It leaves out the time of the last access, which macOS sets itself whenever a file is read. Only the NAS shows that mapping a file into memory changes its status time, so no code maps an original or lets ImageIO open one by its path (`OriginalsAreNotMappedTests`), and `just check-status-time` looks at made-up files on the NAS ([measurements](benchmarks/original-reads.md)). |
| S2 | No user metadata is imported from files; only technical metadata (see D6) may be read. | Metadata whitelist and parser tests. |
| S3 | Disk changes are journaled: plan, journal, execute, commit; moves and renames stay on one volume; undo is planning the inverse (see D13–D14). | Planner/state-machine tests and fake-filesystem crash injection. |
| S4 | The catalog is the source of truth for everything the user adds; the live catalog lives on the Mac's local SSD, never on the NAS; `CatalogWriter` is the single SQL writer. | Single write path, local-only storage rule and architecture tests. |
| S5 | The UI never freezes on the NAS: no NAS or slow file I/O on the main thread; stalls and disconnects are detected and shown. | Main-actor/thread tests and fake slow/stalled filesystem tests. |
| S6 | No cloud, account or network beyond the NAS, except for optional iCloud copies of the catalog backups, which macOS uploads; no offline browsing; catalog backups go to the NAS (which is itself backed up with rustic, decision [0005](decisions/0005-backup-destination.md)), to iCloud Drive, to both or to none, as the user switches them on, run once a day, keep the five most recent versions and the one with the most labels, ratings and keywords (decision [0014](decisions/0014-backup-schedule-and-retention.md)), and a missed backup to the NAS runs when it is reachable again. | No cloud clients; network/storage boundary tests; backup/restore and retention tests. |
| S7 | No rendered output files. | No image-rendering export path. |
| S8 | Scope is fixed: macOS only, one user and one Mac, no camera tethering, no Lightroom Develop-style workspace or separate editing module. | Architecture/scope review; no feature outside the roadmap. |

What makes the window readable and quick is in [PRODUCT.md](../PRODUCT.md#readable-and-quick). Tests of the window look after it, not the domain model.

## Glossary

The ubiquitous language for code, tests, UI copy and docs. A new domain term goes here first.

| Term | Meaning |
|---|---|
| Root folder | The single folder on the NAS added in place with "Add root folder" for an MVP catalog. No Import dialog and no copy or move of files. After adding it, the user chooses an index scope to start with. |
| Index scope | The part of the root folder queued for indexing: either the whole root ("Index everything") or selected folders and their descendants. Only selected scope is indexed; unselected folders remain Not indexed and can be queued later. |
| Selected folders | The folders highlighted in the folder tree, one or several. Index Folder queues all of them as one index scope. |
| Open folder | The one selected folder whose items the grid shows. It stays open while other folders are added to the selection. A folder or a smart collection is open, never both. |
| Open smart collection | The one whose items the grid shows. They stay as they were when it was opened, also those that no longer fit its rules, until the user opens it again, chooses another sort order, shuffles or updates it. |
| Update | (0.2) Said of an open smart collection or a filtered folder: showing what its rules or the filter find now. Only the user does that. |
| Source | What the items of a view come from: a folder or a smart collection. Their IDs can be equal, so a view is only the same one if the source is. |
| Requested folder | The folder or smart collection that the user chose last. The sidebar shows it as selected at once, and it becomes the open one when its photos are there. Until then nothing is open: the photos of the one from before can still be seen, but nothing the user does is done to them. |
| Chosen folder | A folder the user wants indexed, because it was in a queued index scope or was found inside a chosen folder later. chidori indexes new chosen folders by itself until they were completely indexed once. |
| Automatic job | An index job that chidori queued for new folders inside chosen ones, after a rescan or a job of the user's. It can be paused and abandoned like any other, and the user's own jobs replace it. |
| Index state | A folder's coverage state: `notIndexed`, `indexing`, `indexed` or `stale`. Distinct from a volume's availability. |
| Folder mark | The state of a folder in the tree, in words and, if something is left to do, as a symbol after its name, before the color label and the number. It covers the folder and everything known inside it: not indexed, partly indexed or being indexed. A folder that is indexed has no symbol, and only the words say so. It is two arrows in a circle only while an index job reads the folder or one inside it, which the indexer reports in `IndexProgress`; a folder that waits for its turn looks like what is known of it, and the words say that it waits. A folder that is missing or couldn't be read has a triangle instead, and one that may have changed a dashed circle. The folders above it don't show that: one that couldn't be read or may have changed still counts there as what it was, and a missing one doesn't count. |
| Photo count | The number of photos and videos in a folder and all its subfolders, at the end of its row in the tree. Missing items and unsupported files don't count. Where nothing is indexed there is no number, and in a partly indexed folder it is what is known so far. It doesn't depend on Show Photos in Subfolders. Also the number of photos and videos in the whole library that have a keyword or one inside it, each once, in the Keyword List. |
| Index job | A persisted, resumable record of an explicit index scope (`everything` or selected folders). Its status is `queued`, `running`, `interrupted` or `completed`; at most one job is active at a time, completed jobs stay as history and an abandoned job is deleted. |
| Partial coverage | The honest catalog state before the whole root is indexed: counts, search, filters and smart collections that span several folders cover indexed folders only and must indicate that the rest is not indexed. |
| Complete coverage | Everything the user chose is indexed and no index job is active. Folders the user never chose don't count, so coverage can be complete and partial at once. |
| Left to choose | A folder that was never completely indexed, isn't missing, could be read and doesn't wait for a job. The root folder never is, because it can't be chosen. As long as nobody has listed that one, there may be some that chidori doesn't know, and until it is completely indexed, the whole library isn't either. `LeftToIndex` decides this for the message after a job, the toolbar and the details. |
| Message | A line above the photos about something that needs attention or has just happened, with buttons that deal with it. Most can be dismissed; `ProblemState` remembers that for messages about folders. It has a kind, which decides its symbol and place: danger, volume away, problem, waiting, note or done ([DESIGN.md](../DESIGN.md)). |
| Problem of the library | A folder that couldn't be read, a name in two spellings, or a catalog that isn't backed up. It stands in the details while it lasts, wherever the user is, and `LibraryProblems` counts it for the toolbar. A danger and a volume that is away are messages instead. |
| Danger | The kind of message for labels that could be lost, so far only because the catalog is damaged. |
| Volume | A storage location tracked by a stable ID; `GetVolumeStatus` reports whether its mount path currently resolves (`available`/`unavailable`). Mount path is session data. The app looks again when `VolumeMonitor` reports a change. |
| Volume availability | Whether the catalog's root volume currently resolves to an absolute, usable mount path: `available` or `unavailable`. Distinct from folder index state and from a missing media file. |
| Folder | A directory in the root-folder tree; subfolders can appear as tiles before media items in the grid. Unindexed folders are shown as Not indexed, not as empty folders. |
| Known subfolders | Whether a folder's subfolders were ever listed, by expanding it or by indexing it. Until then the folder tree lets the user expand it, because nobody knows what is inside. |
| Folder location | A selected folder expressed as its containing volume identity plus a `RelativePath` from that volume's mount root; the display spelling is preserved. |
| Catalog | The local SQLite database on the Mac's SSD; the source of truth for everything the user adds. Never stored on the NAS. |
| Catalog backup | A complete, checked copy of the catalog in the backup folder, named after its time, its catalog number and how many labels, ratings and keywords it has. |
| Backup folder | An existing folder on the NAS that the user chose for catalog backups, outside the library and possibly on another share. chidori never creates it and only removes files there that it made. Its backups can be switched off, and chidori still remembers it. |
| iCloud copy | A copy of the catalog like a catalog backup, but in the folder "Chidori Backups" in iCloud Drive. Off until the user turns it on. |
| Release | A version of chidori installed with `just release`. Only a release opens the real catalog, thumbnail cache and settings (decision [0018](decisions/0018-versions-and-releases.md)). |
| Development build | Any build that isn't a release, such as `just run`, the tests or a preview. It has its own catalog, thumbnail cache and settings, and says "Development build" in the window title. |
| Catalog number | The number of the newest migration in a catalog, or of the newest one a version of chidori knows. Shown as "catalog v1". Independent of the version. |
| Media item | One indexed regular non-junk file: a photo, video or unsupported file. |
| Selection | The selected photos and videos of the open view, by ID. The grid and the filmstrip share it. |
| Active photo | The one selected photo or video that Loupe view, the details and everything else about a single photo use. There is one whenever something is selected. |
| New photos above | Photos and videos before the ones in view of the grid that a refresh has found since the view opened, and that the user hasn't seen there. New means that chidori didn't know them before, so the ID tells. A button over the grid says how many. |
| Photo / still | A supported still image (JPEG, PNG, GIF, WebP, PSD, TIFF, HEIC/HEIF) that can produce a thumbnail. |
| Video | A supported video container (MKV observed; MP4, M4V, MOV, WebM recognized) shown with a thumbnail and opened in an external player such as IINA. |
| Unsupported file | A regular non-junk file that is not a supported photo or video (for example RAW or an unknown container); shown as a generic tile with no thumbnail. |
| OS/NAS junk | Files and folders that are never indexed: hidden ones, whose names start with a dot (`.DS_Store`, `._*`, `.dtrash`), and `@eaDir`, `#recycle`, `Thumbs.db` and `lost+found`. |
| Capture date | The local clock time when and where a photo or video was taken, read from a photo's EXIF or a video's container metadata. Stored in milliseconds as if that clock showed UTC, so it isn't an exact moment. Decision [0002](decisions/0002-video-metadata-backend.md#capture-date) says how a video's is found. |
| Date added | When the catalog first indexed an item, or when LightCraft imported it if that was taken over ([#470](https://github.com/chidori-photo/chidori/issues/470)). Only sorting uses it: a higher ID, not a later date, makes an item newer. |
| Date modified | When a file on the NAS last changed, as the catalog recorded it while indexing or rescanning. Used only for the Date Modified sort order, never as a capture date (decision [0024](decisions/0024-date-modified-sort.md)). |
| Label | One of the five named color labels (red, yellow, green, blue, purple), shared by folders and media items. |
| Label name | What a color label is called: the name that the user gave it in Settings, such as "To print", or else the word for its color (decision [0027](decisions/0027-own-names-for-color-labels.md)). |
| Rating | What the user thinks of a photo or video: one to five stars, or rejected. Without either it is unrated. Folders have none, and nobody can give an unsupported file one, but a photo that can't be decoded for a while keeps its own (decision [0025](decisions/0025-ratings-and-rejected-photos.md)). |
| Rejected | The rating of a photo that the user wants to delete later. It replaces the stars and is never counted as few of them. chidori deletes nothing. |
| Keyword | A word the user gives to photos and videos, such as "Rome", which can be nested in another, such as "Italy". Identified by ID; names are unique under the same parent and compared in NFC and without case. The user can't add any to an unsupported file, but one that it has from when it was a photo stays (decision [0021](decisions/0021-keywords-in-the-catalog.md)). |
| Keyword tree | All keywords, nested in each other without cycles. It answers what a typed text means, what has to be asked about it, and which keywords to suggest. |
| Implied keyword | A parent of a keyword that a photo has. It isn't stored with the photo, but a search for it finds the photo. |
| Number of keywords | (v0.2) How many keywords a photo was given, which a rule can ask for. Implied keywords don't count, so "Places > Rome" is one (decision [0023](decisions/0023-smart-collections.md#number-of-keywords)). |
| Annotated | Has something that the user added: a color label, a rating or keywords. An annotated item stands for one photo for good. It goes missing when another photo takes its place, and its fingerprint is read before those of others (decision [0017](decisions/0017-folder-states-and-missing-files.md#8-an-item-stands-for-one-photo)). |
| Undo history | The changes to labels, ratings and keywords of photos that can be taken back until chidori quits. One change to a whole selection is one step. A change that changed nothing is none. |
| Left out | Said of a photo that an undo or redo doesn't change, because its file is another one by now, its item is gone, or a match brought it the same or another label, rating or keyword since. `UndoRule` decides it. Also said of an unsupported file in a selection that gets a keyword or rating. |
| Collection | (0.2) A saved set of items. |
| Smart collection | (0.2) A saved rule tree with a name. Which items are in it is worked out when it is opened (decision [0023](decisions/0023-smart-collections.md)). |
| Collection folder | (0.2) A folder for smart collections and other collection folders, made by the user in chidori. It never holds photos, isn't a folder on the NAS, and no rule names it (decision [0023](decisions/0023-smart-collections.md#7-folders)). |
| Rule | (0.2) One condition of a smart collection, such as a keyword or a color label, or a group of rules: all of them, any of them, or not. For each item it is either true or false. |
| Path text | (0.2) What a rule looks for in the path of an item, such as `Winter`, or `/Winter/` for a whole folder name. That path starts with a slash and has the folders below the root folder and the filename. Case and how accents are stored don't matter, but accents do (decision [0023](decisions/0023-smart-collections.md#text-in-the-path)). |
| Rule tree | (0.2) All rules of a smart collection, inside each other. |
| Use | (0.2) Said of a smart collection whose rules name another one, as "is in" or "is not in". |
| Loop | (0.2) Smart collections of which each uses the next, and the last one the first. chidori refuses it. |
| Loupe view | Shows one photo large in the center of the window, in place of the grid. The folder tree and the filmstrip stay. |
| Right panel | Beside the photos on the right, in the grid and in Loupe view. Its sections are about the selection, or in Loupe view about the photo shown. These are Keywording, Recent Keywords and the Keyword List. |
| Keyword List | All keywords as a tree in the right panel, each with a checkbox that says whether all, some or none of the photos have it, or only a keyword inside it. An implied keyword counts as that, not as one that the photos have. Unsupported files don't count, unless nothing else is selected. |
| Top level | Where something is that isn't inside another one: a keyword in no other keyword, and a smart collection or a collection folder in no collection folder. In menus, it is "Top Level". |
| Recent keywords | The nine keywords that the user typed or ticked last, the newest first, in a section of the right panel. Each has a key. Adding one with its key changes none of the numbers, and a new one gets its number when other photos are selected. One that all of the photos have is marked. |
| Chosen keyword | The one keyword that `⇧K` adds to the selected photos, or removes if all of them have it. |
| Large photo | A photo decoded for Loupe view, either as large as fits into the view or with every pixel, for all other zoom levels. Kept only in memory. A video has none, so its thumbnail is shown. |
| Zoom level | How large Loupe view shows a photo: Fit, which is the whole photo, or 50%, 100%, 200% or 400%. At 100%, one pixel of the photo is one pixel of the display. |
| Edit | (0.7) Non-destructive automatic fixes, crop, rotate or flip stored in the catalog; originals never change. |
| Automatic fix | (0.7) One of four switches for a photo: Auto White Balance, Auto Levels, Auto Contrast and Auto Colors. Auto Levels excludes Auto White Balance and Auto Contrast, because it reduces a color cast and stretches the tones itself. |
| Fix values | (0.7) The numbers that the automatic fixes of one photo were worked out to. They are saved, so the photo keeps its look when a later version would work out others. |
| Color cast | A tint over a whole photo, such as orange under a lamp, which also colors what is gray. |
| Population | The items a view can show: those the catalog has in a folder, in the folder and everything below it, or those that a smart collection finds. |
| Filter | Keywords and color labels that hide all other photos of the open view, without changing their order. A photo that no longer fits after a change stays in view until the user updates it or asks for another filter or order. A photo needs all the keywords, its implied ones included, and any one of the labels, or none if "no label" is among them (decision [0021](decisions/0021-keywords-in-the-catalog.md#9-filtering-the-open-view)). |
| Shuffle strategy | How a population is put in random order: uniform, stratified, weighted, distributed or hierarchical (decision [0019](decisions/0019-shuffle-strategies.md)). |
| Grouping criterion | What a shuffle balances, such as folder, capture year, color label or kind. |
| Stratum | The items of a population that share one value of the grouping criterion. Called a group in the app. |
| Shuffle configuration | A strategy with its criterion and options. |
| Shuffle settings | What the user chose for the whole app: a shuffle configuration. What was last chosen for the grouping criterion, the strength and the limit in a row is remembered beside it, for the next strategy that has them. |
| Show Photos in Subfolders | The switch for the whole app that decides whether every folder also shows the photos of all folders below it, in any sort order (decision [0022](decisions/0022-photos-in-subfolders.md)). |
| Shuffle seed | The number that makes a shuffle repeatable. There is one for the whole app, kept with the shuffle settings. Together with a folder's ID it decides how that folder is mixed, so folders with equally many photos still look different. A reshuffle replaces it, and so changes the order of every folder. |
| Ordering session | One established order of a population: shuffled, with a configuration and seed, or sorted by filename or a date (decision [0022](decisions/0022-photos-in-subfolders.md)). It lasts until the user or a listed event replaces it. |
| Stored sort order | Filename, capture date, date modified or date added: an order that follows from what the catalog knows about each item, unlike random order. Across folders, photos that are otherwise equal are ordered by the path of their folder. |
| Thumbnail | An on-demand JPEG preview (512 px longest side) cached as a sharded local file within the user-set size cap, keyed by an immutable versioned cache key. Disposable; never in the catalog or backups. |
| Thumbnail spec | The versioned format definition for a thumbnail: baseline JPEG, maximum pixel size, JPEG quality and renderer version. A spec change produces new cache keys. |
| Thumbnail cache key | The immutable SHA-256 key derived from the thumbnail spec, volume ID, canonical path, file size, modification time and edit version; its hex characters determine the sharded cache path. |
| Thumbnail cache entry | One disposable cache index row: cache key, item ID, thumbnail spec, edit version, file size and last-access time. Used to decide LRU eviction. |
| Thumbnail cache budget | The user-set size cap expressed as high- and low-water marks; once total entry bytes exceed the high mark, LRU entries are evicted until the total is at or below the low mark. |
| Indexer | The service that discovers folders and media items in place, builds and resumes the catalog index, and handles rescans and rename/move detection. |
| Rescan | Re-checking a folder on open or a scheduled full rescan to pick up external changes. |
| Making way | Said of index jobs, checks for changes and fingerprints: they start no new read from the NAS while the user waits for a thumbnail in view or for the photo in Loupe view, and for a moment after that. But each read does so for two seconds at most (decision [0016](decisions/0016-nas-connection-checks.md)). |
| Check for changes | A scheduled rescan of all folders. The user starts it with the command of that name, or chidori does when it is due. It makes way for the user's work and then goes on. |
| Check of chosen folders | A check for changes that the user starts with Check Folder for Changes, for the selected folders and everything inside them. It goes before every other check, doesn't count as the daily one, and says at its end what it found (decision [0017](decisions/0017-folder-states-and-missing-files.md#chosen-folders)). |
| Reading what is left | Reading the photos that have no fingerprint yet, without looking at any folder, so that chidori can recognize them when they move. It begins with those of a folder that was just opened, reads those that can be copies before the rest, starts by itself between checks, and every check and all other work goes first (decision [0017](decisions/0017-folder-states-and-missing-files.md#two-kinds-of-checks)). |
| Quick content hash | File size plus SHA-256 over up to three 64 KiB samples (head, middle, tail; whole file if smaller), computed lazily and used only for unambiguous rename/move matching. Duplicates are distinct media items, never merged. |
| ID snapshot | The immutable list of item IDs a grid or filmstrip renders from, so views handle 3.5M items without holding model objects. |
| Operation plan | (0.5) The pure description of moves and renames to perform, before anything touches disk. |
| Journal | (0.5) The durable record of an operation plan that allows crash recovery and undo. Undo is planning the inverse. |
| Missing file | A catalog item whose file is no longer present on disk, or whose photo, with a label or keywords, another one replaced, kept with `isMissing` and any cached quick fingerprint for rename/move matching; list, relink or remove UI lands in 0.5. |
| Missing folder | A folder confirmed gone from the NAS, kept with everything inside it so that items and labels return if it comes back. |
| Connection check | Decides whether an error means a disconnect or one bad file or folder: the volume must still have the same mount, and an uncached read of a known file must succeed (decision [0016](decisions/0016-nas-connection-checks.md)). |
| Outage | A time in which the connection check fails, because the volume is gone or the NAS doesn't answer. The volume can still be `available` then. |
| Stop rule | What becomes of a folder when indexing ends before finishing it: `stale` if it has items or was completely indexed before, or else `notIndexed`. |
| Failed folder | A folder that couldn't be read although the NAS was connected, with the reason. Other folders continue; the user can retry it. |
| Slow folder | A folder that took longer than the time limit in an index job although the NAS was connected. The job leaves it `indexing` and tries it once more at its end. If it takes too long again, it is a failed folder (decision [0017](decisions/0017-folder-states-and-missing-files.md#slow-folders)). |
| Status time | When anything about a file last changed, as the NAS notes it (`ctime`). Nobody can set it back, and some backup programs read a file again if it is new. Not the modification time, which only says when the content changed. |
| Name conflict | Two names in one folder that differ only by case or Unicode form. One is used; the other is shown to the user. |
| Replaced photo | A photo whose place another one took under the same name. With a color label or keywords it is a missing file from then on, and the new photo is a new item (decision [0017](decisions/0017-folder-states-and-missing-files.md#8-an-item-stands-for-one-photo)). |
| Twins | Photos in the catalog with the same size and, to the second, the same modification time but not the same fingerprint, so that a listing can't tell which is which. Those with a label or keywords are read again by each scheduled rescan, and once more right after they got the first one, because that is for the photo in the file (decision [0017](decisions/0017-folder-states-and-missing-files.md#twins)). |
| Copies | Photos with the same content, whatever their names. Each is an item of its own. Only photos with the same size, width and height can be copies, so their fingerprints are read before the rest (decision [0017](decisions/0017-folder-states-and-missing-files.md#copies-first)). |
| Provisional item | A media item that is new, or took over another file, and hasn't been compared with missing items yet, because it has no fingerprint or a lookup couldn't be trusted. A scheduled rescan matches it or makes it an ordinary item. |
| Port | A protocol the core calls to reach the outside world. Adapters implement ports. |
| Adapter | A concrete implementation of a port that talks to SQLite, the filesystem, ImageIO, Core Image or the system clock. |
| Service | An actor in the imperative shell that coordinates domain logic and ports for one use-case area. |
| Domain | The pure core: rules and values with no I/O, async, clock or randomness. |

## Open architecture decisions

Tracked in [docs/ROADMAP.md](ROADMAP.md) under Decisions → Open. The volume ID strategy on SMB is settled in [decision 0013](decisions/0013-volume-identity-on-smb.md); no architecture decisions are currently open.
