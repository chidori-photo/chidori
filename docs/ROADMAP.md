# chidori roadmap

How chidori gets from an empty repository to a full MVP: releases, milestones, exit criteria, risks and the decisions behind them. See [PRODUCT.md](../PRODUCT.md) for what chidori is and isn't.

## Assumptions
- **No dates.** Development started on 2026-12-20 and has moved much faster than the first estimates, so there are no weeks here. What takes calendar time are the steps only the maintainer can do, listed below.
- **Each release includes its own testing and bug fixing.**

### Steps only the maintainer can do
- Index the first real group and check it on the NAS ([#125](https://github.com/chidori-photo/chidori/issues/125)), and measure thumbnails on it ([#145](https://github.com/chidori-photo/chidori/issues/145)).
- Try each new part of the window by hand, with the keyboard and VoiceOver.
- Restore a backup once, by hand.
- Use chidori every day for two weeks before the MVP is done.
- Provide a writable test folder on the NAS, away from the library, before v0.3.

## Summary

| Release | Theme |
|---|---|
| **MVP** (0.1.0) | Browse and label |
| **v0.2** | Find and organize |
| **v0.3** | File operations |
| **v0.4** | Rotate, flip and crop |

**Why this order:** browsing and labeling is chidori's core purpose and contains the biggest technical risks (grid at 3.5M items, NAS indexing, thumbnails). File operations come after the catalog has proven itself on real data, because they are the only feature that changes the disk. Editing is the most self-contained part, so it comes last. If you need file operations sooner (for example, if NAS folders need cleaning up), swap v0.2 and v0.3.

---

## MVP: Browse and label
**Goal:** use chidori every day to browse and label the real library.

### M0: Spike the hard parts
**Status:** Complete — benchmark results are in [docs/benchmarks/m0.md](benchmarks/m0.md); decisions 0001–0015 are settled.

- Swift fundamentals and a small AppKit tutorial.
- `NSCollectionView` with a custom uniform-grid layout scrolling 3.5M fake items.
- Use [decision 0001](decisions/0001-media-handling.md) for media types before designing the GRDB schema.
- GRDB with a first schema, filled with 3.5M synthetic rows; time `ORDER BY random_key` and a folder query.
- Benchmark still thumbnails (ImageIO) on ~200 real NAS files and video metadata/poster extraction with ffprobe/ffmpeg on ~20 sampled MKV files (ms per file, bytes read per file).
- Time a directory walk of one large NAS folder tree; record file counts, metadata latency and a projected time for 3.5M files. Check volume-ID stability across unmount/remount, and record Unicode normalization, case-only collisions and OS/NAS clutter (`.DS_Store`, `._*`, `@eaDir`, `#recycle` or whatever the real share has).
- Keep build and test commands in `AGENTS.md` and `docs/ARCHITECTURE.md` current; record benchmark results in `docs/benchmarks/m0.md` and decisions in `docs/decisions/`.
- **Exit:** smooth scrolling (target 60 fps) and jump-to-position visible within 200 ms at 3.5M items; benchmark numbers recorded; media handling recorded in decision 0001; video extraction benchmarked; volume-ID stability verified; full-library indexing time projected; SMB clutter, Unicode and case behavior recorded; architecture, build and test commands, and decision log current.

### M1: Catalog and indexer
**Status:** In progress — `CatalogIndexer`, catalog schema and writes, folder rescans, the SwiftUI app shell, root-folder onboarding, index-scope setup and the browsable folder list are implemented. Remaining work and its order are tracked in [issue #102](https://github.com/chidori-photo/chidori/issues/102). Validation on one real folder tree passed; the exit criteria below remain open.

- SwiftPM module layout: `ChidoriDomain`, `ChidoriServices`, `ChidoriPersistence`, `ChidoriFileSystem`, `ChidoriImaging`, app target.
- Schema and migrations: volumes, folders (with index state), media items (photo, video, unsupported), 63-bit non-negative random keys (removed again in catalog 3); display paths plus NFC/case-fold comparison keys; one root folder per catalog.
- "Add root folder" sets the catalog's single root; lightweight index-scope setup lets the user choose "Index everything" or selected folders/subtrees to index first, with unselected folders shown as Not indexed and indexable later ([decision 0015](decisions/0015-index-scope.md)); resumable indexing with batched inserts; indexes that exist from the start.
- Volume IDs (verify stability on SMB); NAS disconnect detection that never blocks the main thread.
- Rescan on folder open plus scheduled rescan; quick content hash for rename and move detection (size and modification-time pre-check, sampled hash, duplicate-content collision handling; folder-open rescan defers hashing so opening a folder never blocks).
- Progress/coverage panel for indexing showing indexed, queued and not-indexed folders and remaining work; partial results stay browsable while indexing continues; partial-coverage indicator wherever counts or results could look complete.
- Folder tree that finds subfolders as folders are expanded, shows for each folder whether everything inside it is indexed, and lets the user index folders from there ([issue #158](https://github.com/chidori-photo/chidori/issues/158)).
- **Exit:** the groups of folders the user chooses, with up to 10,000 photos in one folder, index completely, survive being interrupted, and pick up external changes; partial results can be browsed while indexing; every folder can be reached in the tree before it is indexed, is visibly Not indexed, and can be indexed later without masquerading as empty; disconnecting and reconnecting the NAS is detected without hanging or a false "missing" state.

### M2: Thumbnails, grid and filmstrip
**Status:** Reopened — a review found bugs and showed that the benchmark missed the real grid and a full cache ([#132](https://github.com/chidori-photo/chidori/issues/132), [#145](https://github.com/chidori-photo/chidori/issues/145)). Built so far: thumbnail cache keys/LRU policy, ImageIO/ffmpeg generation, disposable file and cache-index adapters, the `ThumbnailService` actor, and the app's thumbnail request/model/grid/filmstrip wiring are implemented. The grid and filmstrip render from immutable ID snapshots with lazy paging, a bounded decoded-image cache, and a thumbnail size slider; the user-set cache cap is persisted and applied live from macOS Settings. The M2 exit benchmarks pass on synthetic and real-file samples: 40 visible cells fill in 0.87 s cold / 6.0 ms warm on a real-file sample, and a 160-item scroll stays under the 2 MiB cap with peak generation concurrency 8 (see [docs/benchmarks/m2.md](benchmarks/m2.md)).
- `ThumbnailService` actor: on-demand generation, visible cells first, prefetch band, cancellation, shared in-flight jobs.
- Sharded JPEG file cache (512 px) with a separate cache index database, user-set size cap, LRU eviction between high and low thresholds, batched access-time updates and immutable versioned cache keys.
- Video metadata/poster frames through the chosen backend; unsupported files get a generic tile with no thumbnail.
- In-memory `NSCache` of decoded images.
- Grid and filmstrip backed by ID snapshots; thumbnail size slider.
- **Exit:** a first visit to a large folder fills the screen within 2 seconds; the cache stays under its cap under sustained scrolling, with prefetch and cancellation behaving correctly.

### M3: Folders and browsing
**Status:** In progress — tracking is in [issue #64](https://github.com/chidori-photo/chidori/issues/64). Folder and media item color labels, folder sort orders and reshuffle, and media item browser actions have landed; the app remembers the folder, selection and scroll position. The catalog is backed up to the NAS every day; restoring one by hand is still open.
- Folder tree (`NSOutlineView`); grid showing subfolders before media items, with a toggle; Not indexed/stale folder states with Index folder and Index remaining actions.
- Sort by capture date, filename and date added; stable random order with reshuffle.
- Folder, photo and video color labels.
- Quick Look, Reveal in Finder, open videos in an external player (e.g. IINA), remember last folder, selection and scroll position.
- Daily catalog backup to the NAS ([#210](https://github.com/chidori-photo/chidori/issues/210)), moved forward from M5: labels are added by hand from now on, and nothing else copies them off the Mac.
- **Exit:** every folder on the NAS can be browsed and color-labeled; Quick Look, Reveal in Finder and external video opening work; last folder, selection and scroll position survive quitting and relaunching; a backup from the NAS has been restored once by hand.

### M4a: Selecting, ratings and undo
- Select several items in the grid and filmstrip (⌘-click, ⇧-click, ⌘A), held as item IDs and remembered across launches.
- Undo and redo (⌘Z, ⇧⌘Z) for every label and rating, a whole selection as one step. Keywords join in M4b.
- Ratings, and shortcuts that label or rate the whole selection.
- Labels, ratings and later keywords all survive moves and renames on the NAS: extend D17 and [decision 0017](decisions/0017-folder-states-and-missing-files.md), which only cover color labels, before the first rating can be set.
- Right-hand panel with label, rating and technical details: name, folder, capture date, dimensions, duration.
- Filter the open folder, with or without its subfolders, by color label and rating. The v0.2 filter bar extends it.
- **Exit:** one key rates 10,000 selected photos within a second, ⌘Z restores what each had before, and the filter then finds them.

### M4b: Keywords and Loupe view
- Nested keywords with a closure table; keywords in the right-hand panel, with autocomplete.
- Remove a keyword from a selection; rename and delete keywords, so typos don't stay.
- Filter the open folder by keyword too.
- Loupe view for one photo at a time, with zoom and the next and previous photos loaded ahead ([#207](https://github.com/chidori-photo/chidori/issues/207)).
- **Exit:** 2,000 real photos labeled, rated and keyworded in one session with the keyboard only, in the grid and in Loupe view.

### M5: MVP hardening
- Restore from a backup, tested from the NAS to a working library; backups that fail their check are reported and never replace good ones.
- Performance regression tests against the synthetic 3.5M catalog.
- Lightroom-style layout polish; accessibility pass (VoiceOver labels, keyboard focus, labels not shown by color alone).
- **Exit:** two weeks of daily use in which macOS records no hang over 2 seconds, `PRAGMA integrity_check` passes, and the numbers of labels, ratings and keywords only change between backups as the maintainer changed them.

---

## v0.2: Find and organize
**Goal:** find and group what you've labeled.
- Collections and smart collections (rule tree compiled to SQL, golden-file tested).
- Filter bar (label, rating, keyword, capture date, text) for the whole library, reusing the smart-collection compiler.
- Text search with FTS5.
- Move and merge keywords.
- Photo counts in the folder tree and keyword list (counted when needed; cached only if that is too slow).
- **Exit:** any photo can be found within 2 seconds on the 3.5M synthetic catalog by label, keyword, rating, capture date or text.

## v0.3: File operations
**Goal:** reorganize the NAS from inside chidori, safely.
- Catalog check that compares the database to the disk (built first; used to test everything below).
- Pure move/rename planner; journaled executor (plan, journal, execute, commit).
- Move folders and photos; rename files and folders.
- Undo through the journal; same-volume only; collisions, case-only renames, Unicode normalization.
- Crash recovery on launch.
- Moves pause index jobs and rescans, go only into indexed folders, and update the catalog in the same step, so folders keep their IDs, labels and shuffle seeds.
- Reconnect the library after the NAS or its share got a new name ([decision 0013](decisions/0013-volume-identity-on-smb.md)).
- Missing-file handling: list, relink, remove from catalog.
- Stateful property tests with crash injection on a fake filesystem; integration tests on a real SMB share.
- **Exit:** thousands of random moves, renames and undos, with injected crashes, always leave the catalog matching the disk.

## v0.4: Rotate, flip and crop
**Goal:** photos look right in chidori, without changing any file.
- Rotate and flip; crop as a mode in Loupe view; reset. Photos only, not videos.
- Thumbnails rendered with edits; cache keys include the edit version.
- Quick Look, Reveal in Finder and other apps still show the original.
- **Exit:** edits look identical in the grid, filmstrip and Loupe view, and no photo file has changed.

## Later (not scheduled)
- Show a Live Photo (a photo with a short video beside it) as one item. Today they are two ([decision 0001](decisions/0001-media-handling.md)).
- Find exact duplicates, using the stored fingerprints.
- Quick Develop–style adjustments.

---

## Biggest schedule risks

| Risk | Effect | Mitigation |
|---|---|---|
| Grid performance or AppKit learning curve | MVP slips by weeks | M0 spike tests it first, with fake data |
| NAS throughput for thumbnails and indexing | Slow first visits; long first index | Benchmark in M0; embedded previews; resumable jobs |
| SMB quirks (stalls, no change events, Unicode, case) | Hangs, false "missing" files | No NAS I/O on the main thread; rescans; NFC normalization; SMB test suite |
| Swift 6 strict concurrency errors | Lost evenings | Actors from the start; keep the domain pure |
| A macOS, Xcode or Homebrew update | SMB or AppKit behaves differently; videos silently lose their thumbnails without ffmpeg | After an update, run `just check` and the benchmarks, and look at a video; the app says once that ffmpeg is missing |
| Scope creep | Never reaching v0.4 | New ideas go to "Later" unless they replace something |
| Long breaks | Lost context | Short release notes and the decision log after each milestone |

## Decisions

### Made
- Swift, with AppKit for the grid, filmstrip and trees and SwiftUI for panels.
- SQLite through GRDB; catalog on the Mac's local SSD, never on the NAS.
- Hexagonal architecture with a pure core; one SwiftPM module per layer. Details in [docs/ARCHITECTURE.md](ARCHITECTURE.md).
- Unsandboxed app; no security-scoped bookmarks.
- Versions, local releases, and a separate catalog for development builds: [decision 0018](decisions/0018-versions-and-releases.md). The MVP is version 0.1.0.
- Liquid Glass for the toolbar, the sidebar and floating controls, with matte content below, requested by the maintainer: [decision 0020](decisions/0020-liquid-glass.md).
- Shuffle strategies that balance folders, dates, labels or kinds, requested by the maintainer ahead of the milestone order: [decision 0019](decisions/0019-shuffle-strategies.md), [plan](plans/shuffle.md).
- Photo files are never modified; no XMP; no user metadata imported from files (technical EXIF only: capture date, dimensions, orientation).
- On-demand thumbnails with a user-set cache cap.
- Moves and renames limited to the same volume.
- No offline browsing.
- After the roadmap review of 2026-12-22: the library holds phone photos for personal use, so there is no reject flag, RAW support, keyword import, export of catalog data, or editing beyond rotate, flip and crop.
- Grid and Loupe view as in Lightroom Classic, without Compare and Survey. Space opens Quick Look in the grid and zooms in Loupe view.
- Media types, supported formats and unsupported-file behavior: [decision 0001](decisions/0001-media-handling.md).
- Video metadata and poster frames: ffprobe/ffmpeg ([decision 0002](decisions/0002-video-metadata-backend.md)).
- Single root folder: [decision 0003](decisions/0003-single-root-folder.md).
- Ratings, color labels and keyword identity: [decision 0004](decisions/0004-labels-ratings-keywords.md).
- Catalog backups: destination [decision 0005](decisions/0005-backup-destination.md), schedule and retention [decision 0014](decisions/0014-backup-schedule-and-retention.md).
- SMB volume identity: [decision 0013](decisions/0013-volume-identity-on-smb.md).
- NAS connection checks and time limits: [decision 0016](decisions/0016-nas-connection-checks.md).
- Folder states, missing and moved files, colliding names, and the catalog changes they need: [decision 0017](decisions/0017-folder-states-and-missing-files.md).
- SwiftPM `Chidori*` module names: [decision 0006](decisions/0006-swiftpm-module-names.md).
- Path display spelling, canonical keys and keyword normalization: [decision 0007](decisions/0007-path-and-keyword-normalization.md).
- Random order and reshuffle: [decision 0019](decisions/0019-shuffle-strategies.md), which replaced the stored keys of [decision 0008](decisions/0008-random-order.md).
- Duplicate content and quick fingerprint matching: [decision 0009](decisions/0009-quick-content-hash.md).
- Thumbnail files, cache index and cache keys: [decisions 0010–0012](decisions/0010-thumbnail-storage.md).
- Explicit indexing scope, partial-coverage semantics, and indexing by group instead of all at once: [decision 0015](decisions/0015-index-scope.md).

### Open
Each decision is recorded in `docs/decisions/` by its deadline.

None with a deadline right now.
