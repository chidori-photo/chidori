# chidori roadmap

How chidori gets from an empty repository to a full MVP: releases, milestones, exit criteria, risks and the decisions behind them. See [PRODUCT.md](../PRODUCT.md) for what chidori is and isn't.

## Assumptions
- **Effort:** about 8–10 hours a week, one developer.
- **Learning curve included:** the estimates allow for learning Swift and AppKit along the way.
- **Calendar dates are illustrative.** They assume a start on **4 January 2027** (a placeholder, not yet confirmed) and no long breaks. Re-anchor them to your real start date.
- **Each release includes its own testing and bug fixing.** A final buffer covers cross-release hardening.
- **Ranges are honest, not padded.** Hobby projects usually land in the upper half; plan against the upper end of each range and treat the lower end as best case.

## Summary

| Release | Theme | Duration | Cumulative weeks | Illustrative finish |
|---|---|---|---|---|
| **MVP** | Browse and label | 18–28 wks | 18–28 | May–Jul 2027 |
| **v0.2** | Find and organize | 8–12 wks | 26–40 | Jul–Oct 2027 |
| **v0.3** | File operations | 6–9 wks | 32–49 | Aug–Dec 2027 |
| **v0.4** | Edit | 6–11 wks | 38–60 | Sep 2027–Feb 2028 |
| Buffer | Final hardening | 2–4 wks | **40–64** | **Oct 2027–Mar 2028** |

**Why this order:** browsing and labeling is chidori's core purpose and contains the biggest technical risks (grid at 3.5M items, NAS indexing, thumbnails). File operations come after the catalog has proven itself on real data, because they are the only feature that changes the disk. Editing is the most self-contained part, so it comes last. If you need file operations sooner (for example, if NAS folders need cleaning up), swap v0.2 and v0.3.

---

## MVP: Browse and label (18–28 weeks)
**Goal:** use chidori every day to browse and label the real library.

### M0: Spike the hard parts (2–4 weeks)
**Status:** Complete — benchmark results are in [docs/benchmarks/m0.md](benchmarks/m0.md); decisions 0001–0015 are settled.

- Swift fundamentals and a small AppKit tutorial.
- `NSCollectionView` with a custom uniform-grid layout scrolling 3.5M fake items.
- Use [decision 0001](decisions/0001-media-handling.md) for media types before designing the GRDB schema.
- GRDB with a first schema, filled with 3.5M synthetic rows; time `ORDER BY random_key` and a folder query.
- Benchmark still thumbnails (ImageIO) on ~200 real NAS files and video metadata/poster extraction with ffprobe/ffmpeg on ~20 sampled MKV files (ms per file, bytes read per file).
- Time a directory walk of one large NAS folder tree; record file counts, metadata latency and a projected time for 3.5M files. Check volume-ID stability across unmount/remount, and record Unicode normalization, case-only collisions and OS/NAS clutter (`.DS_Store`, `._*`, `@eaDir`, `#recycle` or whatever the real share has).
- Keep build and test commands in `AGENTS.md` and `docs/ARCHITECTURE.md` current; record benchmark results in `docs/benchmarks/m0.md` and decisions in `docs/decisions/`.
- **Exit:** smooth scrolling (target 60 fps) and jump-to-position visible within 200 ms at 3.5M items; benchmark numbers recorded; media handling recorded in decision 0001; video extraction benchmarked; volume-ID stability verified; full-library indexing time projected; SMB clutter, Unicode and case behavior recorded; architecture, build and test commands, and decision log current.

### M1: Catalog and indexer (3–5 weeks)
**Status:** In progress — production SwiftPM package scaffolded; domain foundations, catalog schema (v4 with missing and provisional media state), Add root folder, explicit index-scope setup including selected subtrees and Index Remaining, persisted resumable index jobs, folder/media catalog writes including adoption of missing items and stale-folder marking, media model, read-only filesystem adapter with volume mount resolution, still/video technical metadata readers, the resumable `CatalogIndexer` actor with folder-open and scheduled rescans, grouped index-coverage query, mounted-volume status and disconnect-safe interruption, lazy quick content fingerprinting, the pure rename/move matcher, bounded concurrent metadata decoding, and the SwiftUI app shell with its local-catalog composition root, native folder pickers, root-folder onboarding, background indexing/progress coverage panel, and a browsable folder list with explicit Not indexed/stale states and partial results in place. Real-library subtree validation covered interrupt/resume, simulated disconnect/reconnect, real external changes and scheduled rescans; a full multi-hour library index remains to be run end-to-end.

- SwiftPM module layout: `ChidoriDomain`, `ChidoriServices`, `ChidoriPersistence`, `ChidoriFileSystem`, `ChidoriImaging`, app target.
- Schema and migrations: volumes, folders (with index state), media items (photo, video, unsupported), 63-bit non-negative random keys; display paths plus NFC/case-fold comparison keys; one root folder per catalog.
- "Add root folder" sets the catalog's single root; lightweight index-scope setup lets the user choose "Index everything" or selected folders/subtrees to index first, with unselected folders shown as Not indexed and indexable later ([decision 0015](decisions/0015-index-scope.md)); resumable indexing with batched inserts; secondary indexes built after the first bulk load.
- Volume IDs (verify stability on SMB); NAS disconnect detection that never blocks the main thread.
- Rescan on folder open plus scheduled rescan; quick content hash for rename and move detection (size and modification-time pre-check, sampled hash, duplicate-content collision handling; folder-open rescan defers hashing so opening a folder never blocks).
- Progress/coverage panel for indexing showing indexed, queued and not-indexed folders and remaining work; partial results stay browsable while indexing continues; partial-coverage indicator wherever counts or results could look complete.
- **Exit:** a full index of the real library completes, survives being interrupted, and picks up external changes; partial results can be browsed while indexing; unindexed folders are visibly Not indexed and can be indexed later without masquerading as empty; disconnecting and reconnecting the NAS is detected without hanging or a false "missing" state.

### M2: Thumbnails, grid and filmstrip (4–6 weeks)
- `ThumbnailService` actor: on-demand generation, visible cells first, prefetch band, cancellation, shared in-flight jobs.
- Sharded JPEG file cache (512 px) with a separate cache index database, user-set size cap, LRU eviction between high and low thresholds, batched access-time updates and immutable versioned cache keys.
- Video metadata/poster frames through the chosen backend; unsupported files get a generic tile with no thumbnail.
- In-memory `NSCache` of decoded images.
- Grid and filmstrip backed by ID snapshots; thumbnail size slider.
- **Exit:** a first visit to a large folder fills the screen within 2 seconds; the cache stays under its cap under sustained scrolling, with prefetch and cancellation behaving correctly.

### M3: Folders and browsing (3–4 weeks)
- Folder tree (`NSOutlineView`); grid showing subfolders before media items, with a toggle; Not indexed/stale folder states with Index folder and Index remaining actions.
- Sort by capture date, filename and date added; stable random order with reshuffle.
- Folder, photo and video color labels.
- Quick Look, Reveal in Finder, open videos in an external player (e.g. IINA), remember last folder, selection and scroll position.
- **Exit:** every folder on the NAS can be browsed and color-labeled; Quick Look, Reveal in Finder and external video opening work; last folder, selection and scroll position survive quitting and relaunching.

### M4: Keywords, ratings and shortcuts (3–4 weeks)
- Nested keywords with a closure table; keyword panel; autocomplete.
- Ratings.
- Keyboard shortcuts and batch labeling of the whole selection.
- **Exit:** labeling a selection takes one keystroke or one typed keyword.

### M5: MVP hardening (2–3 weeks)
- Scheduled, versioned catalog backups to a user-set destination off the Mac (for example the NAS or an external drive), with retention and a tested restore; missed backups run when the destination is reachable again.
- Performance regression tests against the synthetic 3.5M catalog.
- Lightroom-style layout polish; accessibility pass (VoiceOver labels, keyboard focus, labels not shown by color alone).
- **Exit:** two weeks of daily use without data loss or a hang. The soak is calendar time and runs alongside the other M5 work; bugs it uncovers are fixed within M5 or, if large, move into the final buffer.

### MVP integration allowance (1–2 weeks)
- Cross-milestone integration, bug fixing and spillover from M5's daily-use soak before calling the MVP done. With it, M0–M5 plus the allowance total 18–28 weeks.

---

## v0.2: Find and organize (8–12 weeks)
**Goal:** find and group what you've labeled.
- Collections and smart collections (rule tree compiled to SQL, golden-file tested).
- Filter bar (label, rating, keyword, text), reusing the smart-collection compiler.
- Text search with FTS5.
- Keyword management: rename, move, merge, delete.
- Photo counts in the folder tree and keyword list (cached, updated incrementally).
- Plain export of catalog data as JSON or CSV.
- **Exit:** any photo can be found within 2 seconds on the 3.5M synthetic catalog by label, keyword, rating or text.

## v0.3: File operations (6–9 weeks)
**Goal:** reorganize the NAS from inside chidori, safely.
- Catalog check that compares the database to the disk (built first; used to test everything below).
- Pure move/rename planner; journaled executor (plan, journal, execute, commit).
- Move folders and photos; rename files and folders.
- Undo through the journal; same-volume only; collisions, case-only renames, Unicode normalization.
- Crash recovery on launch.
- Missing-file handling: list, relink, remove from catalog.
- Stateful property tests with crash injection on a fake filesystem; integration tests on a real SMB share.
- **Exit:** thousands of random moves, renames and undos, with injected crashes, always leave the catalog matching the disk.

## v0.4: Edit (6–11 weeks)
**Goal:** light, non-destructive editing.
- Crop as a mode in Loupe view; rotate and flip.
- Quick Develop–style adjustments with Core Image: sliders for one photo, relative nudges for several.
- Copy/paste and reset of edits; before/after toggle.
- Thumbnails rendered with edits; cache keys include the edit version.
- **Exit:** edits look identical in the grid, filmstrip and Loupe view, and no photo file has changed.

## Final hardening buffer (2–4 weeks)
- Cross-release bug fixes and performance passes.
- Mutation testing on the query compiler and the move journal.
- Review PRODUCT.md and this roadmap against what was built.

## Later (not scheduled)
- Exact and near-duplicate detection.
- Pin thumbnails for collections or folders.
- Keep random-order browsing from pushing other thumbnails out of the cache.

---

## Biggest schedule risks

| Risk | Effect | Mitigation |
|---|---|---|
| Grid performance or AppKit learning curve | MVP slips by weeks | M0 spike tests it first, with fake data |
| NAS throughput for thumbnails and indexing | Slow first visits; long first index | Benchmark in M0; embedded previews; resumable jobs |
| SMB quirks (stalls, no change events, Unicode, case) | Hangs, false "missing" files | No NAS I/O on the main thread; rescans; NFC normalization; SMB test suite |
| Swift 6 strict concurrency errors | Lost evenings | Actors from the start; keep the domain pure |
| Scope creep | Never reaching v0.4 | New ideas go to "Later" unless they replace something |
| Long breaks | Lost context | Short release notes and the decision log after each milestone |

## Decisions

### Made
- Swift, with AppKit for the grid, filmstrip and trees and SwiftUI for panels.
- SQLite through GRDB; catalog on the Mac's local SSD, never on the NAS.
- Hexagonal architecture with a pure core; one SwiftPM module per layer. Details in [docs/ARCHITECTURE.md](ARCHITECTURE.md).
- Unsandboxed app; no security-scoped bookmarks.
- Photo files are never modified; no XMP; no user metadata imported from files (technical EXIF only: capture date, dimensions, orientation).
- On-demand thumbnails with a user-set cache cap.
- Moves and renames limited to the same volume.
- No offline browsing.
- Media handling ([decision 0001](decisions/0001-media-handling.md)): MVP supports JPEG, PNG, GIF, WebP, PSD and HEIC/HEIF stills; videos (MKV observed) are first-class with thumbnails and open in an external player such as IINA; unsupported non-junk files show a generic tile; OS/NAS junk is ignored; no RAW+JPEG or Live Photo pairing.
- Video metadata and poster frames use ffprobe/ffmpeg ([decision 0002](decisions/0002-video-metadata-backend.md)).
- An MVP catalog has exactly one root folder ([decision 0003](decisions/0003-single-root-folder.md)).
- Labels and ratings ([decision 0004](decisions/0004-labels-ratings-keywords.md)): ratings are 0–5 stars with 0 meaning unrated; five named color labels (red, yellow, green, blue, purple) are shared by folders and media items; duplicate keyword sibling names are allowed and keywords are identified by ID.
- Catalog backups go to the NAS, which is backed up with rustic ([decision 0005](decisions/0005-backup-destination.md)); one automatic backup runs per day, keeping the five most recent versions, with thumbnails and caches excluded ([decision 0014](decisions/0014-backup-schedule-and-retention.md)).
- SMB volumes are identified by a normalized server + share key, never by mount path, `f_fsid`, `volumeIdentifier` or username; a server/share rename requires manual relinking ([decision 0013](decisions/0013-volume-identity-on-smb.md)).
- SwiftPM modules use the `Chidori*` prefix ([decision 0006](decisions/0006-swiftpm-module-names.md)).
- Paths keep original display spelling plus an NFC + case-fold comparison key unique per volume; keyword lookup uses the same normalization while keywords stay ID-identified ([decision 0007](decisions/0007-path-and-keyword-normalization.md)).
- Random order uses one stored 63-bit non-negative SplitMix64 key per item with `ORDER BY random_key, id`; reshuffle regenerates only the current result set ([decision 0008](decisions/0008-random-order.md)).
- Duplicate content stays as distinct items; the quick fingerprint (size + SHA-256 of up to three 64 KiB samples) is computed lazily and only auto-matches unambiguous one-to-one rename/move candidates ([decision 0009](decisions/0009-quick-content-hash.md)).
- Thumbnails are disposable sharded JPEG files (512 px) with a separate cache index database, generated by ImageIO or ffmpeg, and immutable versioned cache keys ([decisions 0010–0012](decisions/0010-thumbnail-storage.md)).
- Indexing scope is explicit rather than a Lightroom-style import: choose "Index everything" or selected folders first, keep unselected folders visible as Not indexed, index only selected scope, and show partial coverage honestly ([decision 0015](decisions/0015-index-scope.md)).

### Open
Each decision is recorded in `docs/decisions/` by its deadline.

**Before M1:** none. Volume identity ([decision 0013](decisions/0013-volume-identity-on-smb.md)) and backup schedule/retention ([decision 0014](decisions/0014-backup-schedule-and-retention.md)) are settled.

## First two weeks (M1 start)
1. Production SwiftPM package with the `Chidori*` modules and app target; record exact build, test and lint commands in `AGENTS.md`.
2. Write BDD scenarios in `features/` and test-first `ChidoriDomain` foundations: canonical paths, ratings and labels, random keys and folder index state.
3. Add the first GRDB schema and migrations (volumes, folders with index state, media items, random keys), then the resumable indexer with explicit index scope and progress/coverage.
4. Build "Add root folder" and index-scope onboarding; prove partial results are browsable, interruption-safe and honest about coverage.
