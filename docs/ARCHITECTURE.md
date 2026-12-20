# chidori architecture

Target architecture for chidori, exported from the [Photo DAM architecture whiteboard](Photo%20DAM%20architecture.png) on 2026-12-20. It is the source for module boundaries, dependency rules and the ubiquitous-language glossary. Product truth lives in [PRODUCT.md](../PRODUCT.md); schedule and open decisions live in [docs/ROADMAP.md](ROADMAP.md).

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
| Grid and filmstrip | `NSCollectionView` over an ID snapshot; recycled cells, thumbnail size slider |
| Folder and keyword trees | `NSOutlineView` folder tree and keyword panel |
| Inspector panels | SwiftUI with `@Observable` view models; Lightroom-style single Library workspace |

The app calls services and renders domain values. It owns no SQL, no NAS access and no file operations beyond the services. The composition root in the app target is the only place that wires concrete adapters to ports.

### Services — imperative shell, Swift actors

| Service | Responsibility | Milestone |
|---|---|---|
| `CatalogWriter` | The single SQL writer; serializes catalog mutations | M1 |
| `FileOperations` | Plan, journal, execute, commit moves and renames; undo is planning the inverse | v0.3 |
| `Indexer` | Add root folder, initial and resumable indexing, rescan, quick content hash | M1 |
| `Thumbnails` | On-demand generation, visible cells first, prefetch, cancellation, size-capped cache | M2 |
| `Editing` | Crop, rotate, flip and Quick Develop–style adjustments stored non-destructively | v0.4 |

### Domain — pure, no I/O

No file access, no SQL, no network, no AppKit/SwiftUI, no ambient clock or randomness. Time and randomness enter through ports or explicit parameters.

| Component | Responsibility | Milestone |
|---|---|---|
| Keyword tree and cycle checks | Nested keywords; prevent cycles when moving or merging | M4 |
| Smart-collection rule tree | Rule model and validation; persistence compiles it to SQL and tests it with golden files | v0.2 |
| Move/rename planner | Pure plan for same-volume moves, renames, collisions, case-only and Unicode cases | v0.3 |
| Journal state machine | Legal states and transitions for crash-safe execution and undo | v0.3 |
| SplitMix64 sort keys | Deterministic 64-bit keys for stable random order; reshuffle regenerates them | M3 |
| Cache eviction policy | High/low threshold LRU decisions for the thumbnail disk cache | M2 |

### Ports — protocols

| Port | Purpose | Real adapter |
|---|---|---|
| `FileSystem` | Directory walking, stat, hashing, rename/move; fakeable for crash tests | `FileManager` and `rename()` |
| `CatalogStore` | Named catalog reads and writes; no SQL leaks to the core | GRDB + SQLite (WAL) |
| `ImageDecoder` | Still thumbnails and technical image metadata; video poster frames and metadata once the backend is chosen | ImageIO; video backend TBD |
| `Renderer` | Rendered previews with edits applied | Core Image |
| `VolumeMonitor` | Mount, unmount and disconnect events for NAS volumes | `NSWorkspace` mount notifications |
| `Clock` | Current time for date-added, cache access times and tests | System clock; fake clock in tests |

### Adapters — real implementations

| Adapter | Implements |
|---|---|
| GRDB + SQLite (WAL) | `CatalogStore` / the persistence side of `CatalogWriter` |
| `FileManager` and `rename()` | `FileSystem` |
| ImageIO | `ImageDecoder` for stills |
| Core Image | `Renderer` |
| `NSWorkspace` mount events | `VolumeMonitor` |
| In-memory fakes for tests | Every port, including a fake filesystem with crash injection and a fake clock |

## SwiftPM module map

The roadmap's five modules plus the app target map to the whiteboard layers as follows:

| Layer in whiteboard | SwiftPM module | Contains |
|---|---|---|
| Domain | `DAMDomain` | Pure rules and value types; no I/O, no async, no clock or randomness |
| Services + Ports | `DAMServices` | Use cases, actor services and the port protocols they call |
| Adapters: persistence | `DAMPersistence` | GRDB schema, migrations, `CatalogStore` implementation, named queries |
| Adapters: filesystem | `DAMFileSystem` | `FileManager`, hashing, volume monitor, `rename()` |
| Adapters: imaging | `DAMImaging` | ImageIO, video metadata/poster backend, Core Image |
| App | App target | AppKit/SwiftUI views, composition root, app lifecycle |

Ports are protocols in `DAMServices`; the whiteboard draws them as a separate conceptual box, not a separate SwiftPM module. The `DAM*` prefix is a roadmap placeholder for an app named chidori; whether to keep it or rename to `Chidori*` is an open decision before M1 (see [docs/ROADMAP.md](ROADMAP.md)).

## Dependency rules

- The app depends on services and domain value types. Only the composition root imports concrete adapters.
- Services depend on `DAMDomain` and port protocols. They never import GRDB, ImageIO, Core Image, AppKit or SwiftUI.
- `DAMDomain` imports nothing but the Swift standard library (and Foundation only where it is pure value logic). No I/O, no SQL, no async, no ambient clock or randomness.
- Adapters depend on port protocols and domain value types. Adapters never depend on each other.
- Foreign models (GRDB rows, `CGImage`, `NSImage`, Core Image types, AppKit/SwiftUI views) stay behind the adapter that owns them. Parse NAS paths, filenames, EXIF, video metadata and file sizes into domain types once, where they enter.
- The core returns typed errors and codes, never user-facing sentences. Copy is produced at the presentation layer.
- `CatalogWriter` is the only write path into SQLite. Writes are serialized; reads use named queries through `CatalogStore` and never reach around the port.

## Concurrency and threading

- Swift 6 strict concurrency from the start; actors for shared mutable services (`CatalogWriter`, `Indexer`, `Thumbnails`, `FileOperations`, `Editing`). The domain stays pure and synchronous.
- The main actor is reserved for UI. No NAS or slow file I/O runs on the main thread; NAS stalls and disconnects are detected and shown without hanging the interface.
- `Thumbnails` prioritizes visible cells, prefetches a band ahead, cancels work for cells that scroll away, and shares in-flight jobs for the same item and edit version.
- `Indexer` inserts in batches, keeps partial results browsable while indexing continues, and supports cancellation and resume.
- NAS concurrency is a measured choice, not an assumption: the initial inventory measured ~305 files/s for cold serial directory listing and ~59 files/s with 16 parallel readers on the SMB share. Tune concurrency and batching in M0 against the real NAS.
- The thumbnail cache stays under the user-set size cap with LRU eviction between high and low thresholds and batched access-time updates.

## Data and media rules

- Catalog lives on the Mac's local SSD, never on the NAS. Thumbnails and caches are local; the NAS holds originals.
- Paths are stored normalized to NFC; extension matching is case-insensitive; case-only and Unicode collisions are handled explicitly.
- Each indexed regular non-junk file is a media item with a kind: photo, video or unsupported. OS/NAS junk (`.DS_Store`, `._*`, `@eaDir`, `#recycle`, `Thumbs.db`, `lost+found`) is never indexed. Symlinks and other non-regular entries are skipped. See [decision 0001](decisions/0001-media-handling.md).
- Photo files are never modified; no XMP sidecars, Finder tags or extended attributes are written. Only technical metadata may be read (photo EXIF: capture date, dimensions, orientation; video container: duration, dimensions, codec, capture date).
- File moves and renames exist only in v0.3 and only through plan, journal, execute, commit. Moves and renames stay on the same volume; undo is planning the inverse.

## Glossary

The ubiquitous language for code, tests, UI copy and docs. A new domain term goes here first.

| Term | Meaning |
|---|---|
| Root folder | A folder on the NAS added in place with "Add root folder". No Import dialog and no copy or move of files. |
| Volume | A mounted storage location tracked by a stable ID; its online/offline state is observed by `VolumeMonitor`. |
| Folder | A directory in the root-folder tree; subfolders can appear as tiles before media items in the grid. |
| Catalog | The local SQLite database on the Mac's SSD; the source of truth for everything the user adds. Never stored on the NAS. |
| Media item | One indexed regular non-junk file: a photo, video or unsupported file. |
| Photo / still | A supported still image (JPEG, PNG, GIF, WebP, PSD, HEIC/HEIF) that can produce a thumbnail. |
| Video | A supported video container (MKV observed; MP4, M4V, MOV, WebM recognized) shown with a thumbnail and opened in an external player such as IINA. |
| Unsupported file | A regular non-junk file that is not a supported photo or video (for example RAW or an unknown container); shown as a generic tile with no thumbnail. |
| OS/NAS junk | Metadata files and directories that are never indexed, such as `.DS_Store`, `._*`, `@eaDir`, `#recycle`, `Thumbs.db` and `lost+found`. |
| Capture date | Technical creation time read from a photo's EXIF or a video's container metadata. |
| Date added | When the catalog first indexed an item. |
| Label | One of the color labels, each always shown with a name and never by color alone. |
| Rating | The user's star rating stored in the catalog. |
| Keyword | A nested user term stored in a closure table, with cycle checks on moves and merges. |
| Collection | (v0.2) A saved set of items. |
| Smart collection | (v0.2) A saved rule tree, validated in the domain and compiled to SQL in persistence. |
| Edit | (v0.4) Non-destructive crop, rotate, flip or Quick Develop–style adjustment stored in the catalog; originals never change. |
| Random key | A deterministic 64-bit key (SplitMix64) stored per item for stable random order; reshuffle generates a new set. |
| Thumbnail | An on-demand preview cached on local disk within the user-set size cap. Cache keys include file identity and edit version. |
| Indexer | The service that discovers folders and media items in place, builds and resumes the catalog index, and handles rescans and rename/move detection. |
| Rescan | Re-checking a folder on open or a scheduled full rescan to pick up external changes. |
| Quick content hash | A cheap content fingerprint (size and modification-time pre-check plus sampled hash) used to detect renames and moves on rescan. |
| ID snapshot | The immutable list of item IDs a grid or filmstrip renders from, so views handle 3.5M items without holding model objects. |
| Operation plan | (v0.3) The pure description of moves and renames to perform, before anything touches disk. |
| Journal | (v0.3) The durable record of an operation plan that allows crash recovery and undo. Undo is planning the inverse. |
| Missing file | A catalog item whose file is no longer present on disk; handled in v0.3 by list, relink or remove from catalog. |
| Port | A protocol the core calls to reach the outside world. Adapters implement ports. |
| Adapter | A concrete implementation of a port that talks to SQLite, the filesystem, ImageIO, Core Image or the system clock. |
| Service | An actor in the imperative shell that coordinates domain logic and ports for one use-case area. |
| Domain | The pure core: rules and values with no I/O, async, clock or randomness. |

## Open architecture decisions

Tracked in [docs/ROADMAP.md](ROADMAP.md) under Decisions → Open:

- **Module naming and boundaries:** keep the `DAM*` prefixes or rename to `Chidori*`; confirm the mapping above before M1.
- **Video metadata and poster-frame backend:** how MKV and other non-AVFoundation containers are decoded (for example ffmpeg/ffprobe), decided before M0/M2.
- **Volume ID strategy on SMB:** verified in M0.
- **Thumbnail storage, format and cache-key invalidation:** decided before M2.
