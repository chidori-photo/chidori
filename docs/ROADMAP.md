# chidori roadmap

How chidori gets from an empty repository to a full MVP: releases, milestones, exit criteria, risks and the decisions behind them. See [PRODUCT.md](../PRODUCT.md) for what chidori is and isn't.

## Assumptions
- **No dates.** Development started on 2026-12-20 and has moved much faster than the first estimates, so there are no weeks here. What takes calendar time are the steps only the maintainer can do, listed below.
- **Each release includes its own testing and bug fixing.**

### Steps only the maintainer can do
- Index the first real group and check it on the NAS ([#125](https://github.com/chidori-photo/chidori/issues/125)), and later measure thumbnails on it ([#145](https://github.com/chidori-photo/chidori/issues/145)).
- Try each new part of the window by hand, with the keyboard and VoiceOver.
- Restore a backup once, by hand ([#70](https://github.com/chidori-photo/chidori/issues/70)).
- Use chidori every day for two weeks. This follows 0.1.0 and doesn't hold it up.
- Provide a writable test folder on the NAS, away from the library, before v0.3.

## Summary

| Release | Theme |
|---|---|
| **MVP** (0.1.0) | Browse and keyword |
| **v0.2** | Find and organize |
| **v0.3** | File operations |
| **v0.4** | Quick Develop: automatic fixes, rotate, flip and crop |

**Why this order:** browsing and keywording is chidori's core purpose and contains the biggest technical risks (grid at 3.5M items, NAS indexing, thumbnails). File operations come after the catalog has proven itself on real data, because they are the only feature that changes the disk. Editing is the most self-contained part, so it comes last. If you need file operations sooner (for example, if NAS folders need cleaning up), swap v0.2 and v0.3.

---

## MVP: Browse and keyword
**Goal:** use chidori every day to give photos keywords and find them again, without fear of losing that work.

A fix or feature belongs here only if that goal needs it. Everything else waits, however useful it is.

**0.1.0 doesn't wait for everything below.** The maintainer decided on 2026-12-24 that these don't hold it up. They stay open and are done afterwards:
- Restoring a backup by hand ([#70](https://github.com/chidori-photo/chidori/issues/70)).
- 2,000 real photos with keywords in one session, the checks by hand with VoiceOver and the keyboard, and two weeks of daily use ([#267](https://github.com/chidori-photo/chidori/issues/267)).
- Renaming and deleting keywords ([#251](https://github.com/chidori-photo/chidori/issues/251)), what is left of the accessibility fixes, and small things in keywords ([#323](https://github.com/chidori-photo/chidori/issues/323)).

Small milestones, each of which ends in something the user can do. Their issues are in [GitHub's milestones](https://github.com/chidori-photo/chidori/milestones), and [Up next](https://github.com/chidori-photo/chidori/issues/243) has the order of work.

**Built so far:** the catalog, indexing by groups of folders, daily checks for changes that recognize moved photos and also come due while chidori is closed, thumbnails, the grid, the filmstrip and the folder tree with the number of photos in each folder, the number of photos of each keyword, sorting and shuffling with or without the photos of subfolders, color labels, a filter for the open folder, Loupe view, daily catalog backups, releases, and the Liquid Glass window. Until 2026-12-23 the plan had the milestones M0 to M5, which older documents still name. M0 to M3 is what is built; what was left of M1 to M5 is below. Benchmarks are in [docs/benchmarks/](benchmarks/).

### 1. First real group
- Index one group of about 50,000 photos, including one of the largest folders, and use it ([#125](https://github.com/chidori-photo/chidori/issues/125)). Whatever bothers there moves up.
- **Exit:** the group is completely indexed, survived an interruption, and is browsed. A labeled photo that moves to another folder keeps its label.

### 2. Keywords
As in Lightroom Classic: switch between the grid and the large view, with the same selection and the same keywords panel on the right.
- Decide how nested keywords are stored, and how they survive moves and renames on the NAS ([#246](https://github.com/chidori-photo/chidori/issues/246)).
- Select several photos ([#247](https://github.com/chidori-photo/chidori/issues/247)).
- Add and remove keywords, with autocomplete, in the right-hand panel ([#248](https://github.com/chidori-photo/chidori/issues/248)), and see all keywords there as a tree ([#268](https://github.com/chidori-photo/chidori/issues/268)). In the grid they go to the whole selection, in Loupe view only to the photo shown.
- Loupe view for one photo at a time, with zoom and the next and previous photos loaded ahead ([#207](https://github.com/chidori-photo/chidori/issues/207)).
- Undo and redo ([#249](https://github.com/chidori-photo/chidori/issues/249)); rename and delete keywords ([#251](https://github.com/chidori-photo/chidori/issues/251)); move a keyword that a typed path would create a second time ([#389](https://github.com/chidori-photo/chidori/issues/389)), or that I choose a new place for ([#531](https://github.com/chidori-photo/chidori/issues/531)).
- Filter the open folder, with or without its subfolders, by keyword and color label ([#250](https://github.com/chidori-photo/chidori/issues/250)).
- **Exit:** 2,000 real photos get keywords in one session with the keyboard only, in the grid and in Loupe view. 10,000 selected photos get one within a second, ⌘Z restores what each had before, and the filter finds them.

### 3. Two weeks of daily use
- Soon after 0.1.0, and before thousands of photos have keywords, restore a backup once by hand ([#70](https://github.com/chidori-photo/chidori/issues/70)).
- Accessibility pass of the whole window: VoiceOver, keyboard focus, contrast, full screen.
- **Exit:** two weeks of daily use in which macOS records no hang over 2 seconds, `PRAGMA integrity_check` passes, and the numbers of labels and keywords only change between backups as the maintainer changed them.

---

## After the MVP, or as soon as it bothers

### NAS outages
Until then, reopening chidori or Check for Changes helps in most cases.
- The NAS going away and coming back is noticed, and nothing stays outdated or empty because of it ([#116](https://github.com/chidori-photo/chidori/issues/116), [#113](https://github.com/chidori-photo/chidori/issues/113), [#142](https://github.com/chidori-photo/chidori/issues/142)).
- Neither a stalled NAS nor a damaged thumbnail cache stops the app ([#395](https://github.com/chidori-photo/chidori/issues/395), [#139](https://github.com/chidori-photo/chidori/issues/139)).
- **Exit:** a real outage and a stall cause no hang and no false "missing".

### Fast in big folders
- Thumbnails that stay while a folder refreshes, are decoded off the main thread, and are sharp ([#138](https://github.com/chidori-photo/chidori/issues/138), [#140](https://github.com/chidori-photo/chidori/issues/140), [#141](https://github.com/chidori-photo/chidori/issues/141), [#143](https://github.com/chidori-photo/chidori/issues/143), [#144](https://github.com/chidori-photo/chidori/issues/144)), and show HDR videos as bright as they are ([#253](https://github.com/chidori-photo/chidori/issues/253)).
- **Exit:** in a real folder of 10,000 photos, a first visit fills the screen within 2 seconds, scrolling stays smooth, and the cache stays under its limit ([#145](https://github.com/chidori-photo/chidori/issues/145)).

### Ratings and quick labels
- Ratings, which survive moves like keywords do; one key rates or color-labels the whole selection ([#252](https://github.com/chidori-photo/chidori/issues/252)).
- The right-hand panel also shows technical details: name, folder, capture date, dimensions, duration.
- The filter also finds ratings, and a smart collection can ask for them.
- **Exit:** one key rates 10,000 selected photos within a second, and the filter then finds them.

---

## v0.2: Find and organize
**Goal:** find and group what you've labeled.
- Collections and smart collections ([decision 0023](decisions/0023-smart-collections.md)). The catalog can save smart collections in folders and find their photos. The window makes them of a filter or in an editor, lists, opens, updates, edits, renames, duplicates, moves and deletes them, and makes and deletes folders for them. The editor says how many photos fit, and moves rules by dragging and with the keys. Filtering an open one is missing.
- Filter bar (label, rating, keyword, capture date, text) for the whole library, reusing the smart-collection compiler.
- Text search with FTS5.
- Move keywords by dragging, and merge two of them.
- **Exit:** any photo can be found within 2 seconds on the 3.5M synthetic catalog by label, keyword, rating, capture date or text.
- **Release:** the maintainer authorized the agent on 2026-12-24 to run `just release 0.2.0` without asking again, once it is confident that 0.2.0 is ready. Ready is judged against this section. The release comes from a clean, up-to-date `main` whose checks pass, without unfinished or unreviewed branches. Its report says what 0.2.0 includes, what was still open and why it was ready. This covers 0.2.0 only: every other release, any 0.1.x before it included, needs approval each time.

## v0.3: File operations
**Goal:** reorganize the NAS from inside chidori, safely.
- Catalog check that compares the database to the disk (built first; used to test everything below).
- Pure move/rename planner; journaled executor (plan, journal, execute, commit).
- Move folders and photos; rename files and folders.
- Undo through the journal; same-volume only; collisions, case-only renames, Unicode normalization.
- Crash recovery on launch.
- Moves pause index jobs and rescans, go only into indexed folders, and update the catalog in the same step, so folders keep their IDs and labels.
- Reconnect the library after the NAS or its share got a new name ([decision 0013](decisions/0013-volume-identity-on-smb.md)).
- Missing-file handling: list, relink, remove from catalog.
- Stateful property tests with crash injection on a fake filesystem; integration tests on a real SMB share.
- **Exit:** thousands of random moves, renames and undos, with injected crashes, always leave the catalog matching the disk.

## v0.4: Quick Develop
**Goal:** photos look right in chidori, without changing any file.
- A Quick Develop section in the right-hand panel, for the whole selection in the grid and the photo shown in Loupe view.
- Four one-click fixes, as in Affinity Photo: Auto Levels, Auto Contrast, Auto Colors and Auto White Balance ([#270](https://github.com/chidori-photo/chidori/issues/270)). No sliders. The calculation exists already; the switches, saving and the final limits are missing.
- Rotate and flip; crop as a mode in Loupe view; reset. Photos only, not videos.
- Thumbnails rendered with edits; cache keys include the edit version.
- Reveal in Finder and other apps still show the original.
- **Exit:** edits look identical in the grid, filmstrip and Loupe view, and no photo file has changed.

## Later (not scheduled)
- **Analyzing photos on the Mac,** with Apple's Vision framework and never in the cloud. chidori only suggests; it saves nothing the user hasn't accepted. In this order:
  - Suggest keywords for untagged photos ([#273](https://github.com/chidori-photo/chidori/issues/273)).
  - Find photos by the text in them, such as signs, receipts and screenshots.
  - Show nearly identical photos as a group, so that they can be tagged together.
  - Straighten the horizon with one click when cropping (v0.4, if it is simple).
- Subfolders as tiles in the grid ([#66](https://github.com/chidori-photo/chidori/issues/66)). The folder tree covers this for now.
- Show a Live Photo (a photo with a short video beside it) as one item. Today they are two ([decision 0001](decisions/0001-media-handling.md)).
- Find exact duplicates, using the stored fingerprints.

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
- State of the window lives in small parts, `AppModel` only connects them, and a test keeps it from growing: [decision 0028](decisions/0028-state-in-small-parts.md).
- SQLite through GRDB; catalog on the Mac's local SSD, never on the NAS.
- Hexagonal architecture with a pure core; one SwiftPM module per layer. Details in [docs/ARCHITECTURE.md](ARCHITECTURE.md).
- Unsandboxed app; no security-scoped bookmarks.
- Versions, local releases, and a separate catalog for development builds: [decision 0018](decisions/0018-versions-and-releases.md). The MVP is version 0.1.0.
- Liquid Glass for the toolbar, the sidebar and floating controls, with matte content below, requested by the maintainer: [decision 0020](decisions/0020-liquid-glass.md).
- Shuffle strategies that balance folders, dates, labels or kinds, requested by the maintainer ahead of the milestone order: [decision 0019](decisions/0019-shuffle-strategies.md), [plan](plans/shuffle.md). Its section 8, subfolders only in random order, is replaced by [decision 0022](decisions/0022-photos-in-subfolders.md). Since 2026-12-24 there is one shuffle seed for the whole app, so a reshuffle changes every folder. Since 2026-12-27 the toolbar offers the five strategies themselves, and there are no presets.
- Photos of all subfolders in every sort order, with one switch for the whole app in the toolbar and the View menu, requested by the maintainer: [decision 0022](decisions/0022-photos-in-subfolders.md).
- Photos without a capture date get a separate Date Modified sort order instead of mixing file dates into Capture Date: [decision 0024](decisions/0024-date-modified-sort.md).
- Photo files are never modified; no XMP; no user metadata imported from files (technical EXIF only: capture date, dimensions, orientation).
- On-demand thumbnails with a user-set cache cap.
- Moves and renames limited to the same volume.
- No offline browsing.
- After the roadmap review of 2026-12-22: the library holds phone photos for personal use, so there is no RAW support, keyword import, export of catalog data, or editing beyond rotate, flip and crop.
- Grid and Loupe view as in Lightroom Classic, without Compare and Survey. The keys are Lightroom's too, and Loupe view replaces Quick Look ([DESIGN.md](../DESIGN.md#keyboard)).
- Media types, supported formats and unsupported-file behavior: [decision 0001](decisions/0001-media-handling.md).
- Video metadata and poster frames: ffprobe/ffmpeg ([decision 0002](decisions/0002-video-metadata-backend.md)).
- Single root folder: [decision 0003](decisions/0003-single-root-folder.md).
- Ratings, color labels and keyword identity: [decision 0004](decisions/0004-labels-ratings-keywords.md).
- The user's own names for the color labels are in the catalog, and no two labels are called the same: [decision 0027](decisions/0027-own-names-for-color-labels.md).
- Rejected is a rating and means "to be deleted later", decided by the maintainer on 2026-12-25: [decision 0025](decisions/0025-ratings-and-rejected-photos.md). It replaces two earlier decisions: no reject flag (2026-12-22), and a color label for such photos (2026-12-24). There are no other flags. Only photos and videos have ratings.
- How nested keywords are stored, follow their photos and can be undone: [decision 0021](decisions/0021-keywords-in-the-catalog.md). Only photos and videos have keywords, not folders, and nobody can add any to an unsupported file.
- Which rules smart collections have, how they are stored, what refuses loops, and folders for them: [decision 0023](decisions/0023-smart-collections.md).
- Catalog backups: destination [decision 0005](decisions/0005-backup-destination.md), schedule and retention [decision 0014](decisions/0014-backup-schedule-and-retention.md).
- SMB volume identity: [decision 0013](decisions/0013-volume-identity-on-smb.md).
- NAS connection checks and time limits: [decision 0016](decisions/0016-nas-connection-checks.md).
- Folder states, missing and moved files, colliding names, and the catalog changes they need: [decision 0017](decisions/0017-folder-states-and-missing-files.md).
- SwiftPM `Chidori*` module names: [decision 0006](decisions/0006-swiftpm-module-names.md).
- Path display spelling, canonical keys and keyword normalization: [decision 0007](decisions/0007-path-and-keyword-normalization.md).
- Random order and reshuffle, both in the grid's toolbar: [decision 0019](decisions/0019-shuffle-strategies.md), which replaced the stored keys of [decision 0008](decisions/0008-random-order.md).
- Duplicate content and quick fingerprint matching: [decision 0009](decisions/0009-quick-content-hash.md).
- Thumbnail files, cache index and cache keys: [decisions 0010–0012](decisions/0010-thumbnail-storage.md).
- Closing the window doesn't quit chidori: indexing, checks and backups go on: [decision 0026](decisions/0026-running-without-a-window.md).
- Explicit indexing scope, partial-coverage semantics, and indexing by group instead of all at once: [decision 0015](decisions/0015-index-scope.md).

### Open
Each decision is recorded in `docs/decisions/` by its deadline.

None with a deadline right now.
