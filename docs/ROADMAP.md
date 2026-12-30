# chidori roadmap

How chidori gets from an empty repository to a full MVP: releases, milestones, exit criteria, risks and the decisions behind them. See [PRODUCT.md](../PRODUCT.md) for what chidori is and isn't.

## Assumptions
- **No dates.** Development started on 2026-12-20 and has moved much faster than the first estimates, so there are no weeks here. What takes calendar time are the steps only the maintainer can do, listed below.
- **Each release includes its own testing and bug fixing.**

### Steps only the maintainer can do
- Index the first real group and check it on the NAS ([#125](https://github.com/chidori-photo/chidori/issues/125)), and later measure thumbnails on it ([#145](https://github.com/chidori-photo/chidori/issues/145)).
- Try each new part of the window by hand, also with the keyboard.
- Restore a backup once, by hand ([#70](https://github.com/chidori-photo/chidori/issues/70)).
- Use chidori every day for two weeks. This follows 0.1.0 and doesn't hold it up.
- Provide a writable test folder on the NAS, away from the library, before 0.3.

## Summary

**One promise for each version** (decided by the maintainer on 2026-12-27, instead of three large ones). A version is done when its promise holds, not when a list is empty. Everything else, such as small improvements, looks and checks of the code, goes into the versions in between (0.2.1, 0.2.2, …).

| Release | Promise |
|---|---|
| **0.1** (MVP, released on 2026-12-24) | I can browse and keyword |
| **0.2** (released on 2026-12-28) | chidori is my only photo app |
| **0.3** (current) | What I add stays, whatever happens outside |
| **0.4** | I find anything |
| **0.5** | I can rename safely |
| **0.6** | I can move safely |
| **0.7** | Photos look right |
| **0.8** | I can crop |

**Why this order:** once LightCraft is gone, keywords and labels exist only in chidori, so protecting them comes before finding more with them. Files on the NAS change only after that, and first by renaming, which needs the same safety as moving but can break less. Editing is the most self-contained part, so it comes last. The issues of each version are in [GitHub's milestones](https://github.com/chidori-photo/chidori/milestones).

**Releases:** the maintainer allowed the agent on 2026-12-27 to release each `0.x.0` with `just release` without asking again, once its promise holds. The release comes from a clean, up-to-date `main` whose checks pass, without unfinished or unreviewed work that belongs to it, and with a fresh backup of the catalog if the version changes it. Its report says what the version includes, what is still open and why it was ready. The versions in between need his approval each time.

---

## MVP: Browse and keyword
**Goal:** use chidori every day to give photos keywords and find them again, without fear of losing that work.

A fix or feature belongs here only if that goal needs it. Everything else waits, however useful it is.

**0.1.0 doesn't wait for everything below.** The maintainer decided on 2026-12-24 that these don't hold it up. They stay open and are done afterwards:
- Restoring a backup by hand ([#70](https://github.com/chidori-photo/chidori/issues/70)).
- 2,000 real photos with keywords in one session, the checks by hand with the keyboard, and two weeks of daily use ([#267](https://github.com/chidori-photo/chidori/issues/267)).
- Renaming and deleting keywords ([#251](https://github.com/chidori-photo/chidori/issues/251)), and small things in keywords ([#323](https://github.com/chidori-photo/chidori/issues/323)).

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
- One look at the whole window: with the keyboard only, in full screen, and whether everything is easy to read.
- **Exit:** two weeks of daily use in which macOS records no hang over 2 seconds, `PRAGMA integrity_check` passes, and the numbers of labels and keywords only change between backups as the maintainer changed them.

---

## 0.2: chidori is my only photo app
**Goal:** LightCraft isn't needed anymore.
- Take over keywords, color labels, dates of import and smart collections once ([#470](https://github.com/chidori-photo/chidori/issues/470)). For that, a rule for the number of keywords ([#968](https://github.com/chidori-photo/chidori/issues/968)) and TIFF photos ([#969](https://github.com/chidori-photo/chidori/issues/969)). (done)
- Smart collections ([decision 0023](decisions/0023-smart-collections.md)): made of a filter or in an editor, in folders, with a live count. (done)
- Ratings and quick labels: one key for each, and a filter for both. (done)
- Clean up names on the NAS that cause trouble, once ([#970](https://github.com/chidori-photo/chidori/issues/970)). (done; v0.1.40 is the last version with the programs for both)
- **Exit:** the takeover is in place and its check passed. The smart collections find the same photos as in LightCraft, or a difference is explained. No file on the NAS has a made-up name in chidori, except a few exact copies that nobody can tell apart, decided by the maintainer on 2026-12-28; they keep their names until chidori can rename (0.5).

## 0.3: What I add stays, whatever happens outside
**Goal:** labels, ratings and keywords survive everything that happens to the files.
- A label reaches the photo I see, also if its file was just replaced ([#642](https://github.com/chidori-photo/chidori/issues/642), done), and a renamed folder keeps everything ([#643](https://github.com/chidori-photo/chidori/issues/643)).
- The rules behind this are invariants with tests ([#965](https://github.com/chidori-photo/chidori/issues/965)). (done)
- Another backup after a lot of work ([#915](https://github.com/chidori-photo/chidori/issues/915)). (done)
- A label never lands on a photo that only took the place of another one ([#1117](https://github.com/nledford/chidori/issues/1117)), and doesn't wait for indexing ([#903](https://github.com/nledford/chidori/issues/903)).
- An event log says what chidori did ([#1150](https://github.com/nledford/chidori/issues/1150)).
- Changes outside chidori are noticed soon, also the first ones of a check ([#1180](https://github.com/nledford/chidori/issues/1180)), and I can say which folder to check first ([#630](https://github.com/chidori-photo/chidori/issues/630), [#637](https://github.com/chidori-photo/chidori/issues/637), done).
- The rest about outages of the NAS ([#113](https://github.com/chidori-photo/chidori/issues/113), [#395](https://github.com/chidori-photo/chidori/issues/395), [#535](https://github.com/chidori-photo/chidori/issues/535)).
- **Exit:** renamed folders and replaced files in a test folder on the NAS lose nothing. A changed folder is noticed within minutes. A real outage and a stall cause no hang and no false "missing". Two weeks of daily use without lost work ([#267](https://github.com/chidori-photo/chidori/issues/267)).

## After 0.3: deleting
In the versions between 0.3 and 0.4, decided by the maintainer on 2026-12-30 ([#1226](https://github.com/nledford/chidori/issues/1226), [decision 0032](decisions/0032-deleting-photos-and-folders.md)).
- Delete the rejected photos of a view from the NAS and from the catalog, then selected photos, and folders last.
- It waits for the protection of labels in 0.3, because both change how checks work, and not for the two weeks of daily use.
- **Exit:** in thousands of random orders with crashes, outages and replaced files, no file goes that wasn't ordered, and the catalog matches the NAS or says what is in doubt.

## 0.4: I find anything
**Goal:** any photo, wherever it is, and back again.
- Search the whole library by label, rating, keyword, capture date and text, with the rules of smart collections and FTS5 ([#543](https://github.com/chidori-photo/chidori/issues/543)).
- Smart collections with the number of their photos and a filter ([#658](https://github.com/chidori-photo/chidori/issues/658), [#897](https://github.com/chidori-photo/chidori/issues/897)).
- The left sidebar leads to everything, also to what was added last, to missing photos and to each keyword ([#998](https://github.com/nledford/chidori/issues/998), [#879](https://github.com/nledford/chidori/issues/879)).
- Each folder remembers its place, with Back and Forward ([#873](https://github.com/chidori-photo/chidori/issues/873)).
- **Exit:** any photo can be found within 2 seconds on the 3.5M synthetic catalog by label, keyword, rating, capture date or text.

## 0.5: I can rename safely
**Goal:** the first version that changes something on the NAS, and only names.
- Catalog check that compares the database to the disk (built first; used to test everything below).
- Pure planner; journaled executor (plan, journal, execute, commit).
- Rename photos and folders, one or many with a pattern, also with a CUID.
- Undo through the journal; collisions, case-only renames, Unicode normalization.
- Crash recovery on launch.
- The catalog is updated in the same step, so folders and photos keep their IDs, labels and thumbnails.
- Stateful property tests with crash injection on a fake filesystem; integration tests on a real SMB share.
- **Exit:** thousands of random renames and undos, with injected crashes, always leave the catalog matching the disk.

## 0.6: I can move safely
**Goal:** reorganize the NAS from inside chidori.
- Move photos and folders to another folder, on the same volume only and only into indexed folders, on the foundation of 0.5.
- Moves pause index jobs and checks.
- Missing-file handling: list, relink, remove from catalog.
- **Exit:** the same proof as in 0.5, with moves.

## 0.7: Photos look right
**Goal:** photos look right in chidori, without changing any file.
- A Quick Develop section in the right-hand panel, for the whole selection in the grid and the photo shown in Loupe view.
- Four one-click fixes, as in Affinity Photo: Auto Levels, Auto Contrast, Auto Colors and Auto White Balance ([#270](https://github.com/chidori-photo/chidori/issues/270)). No sliders. The calculation exists already; the switches, saving and the final limits are missing.
- Rotate and flip; reset. Photos only, not videos.
- Thumbnails rendered with edits; cache keys include the edit version.
- Reveal in Finder and other apps still show the original.
- **Exit:** edits look identical in the grid, filmstrip and Loupe view, and no photo file has changed.

## 0.8: I can crop
**Goal:** the part of the photo that matters.
- Crop as a mode in Loupe view, with straightening and reset, in the same Quick Develop section.
- **Exit:** as in 0.7.

## Later (not scheduled)
- Find exact copies ([#546](https://github.com/chidori-photo/chidori/issues/546)). All files stay in place.
- **Analyzing photos on the Mac,** with Apple's Vision framework and never in the cloud. chidori only suggests; it saves nothing the user hasn't accepted. In this order:
  - Suggest keywords for untagged photos ([#273](https://github.com/chidori-photo/chidori/issues/273)).
  - Find photos by the text in them, such as signs, receipts and screenshots.
  - Show nearly identical photos as a group, so that they can be tagged together.
  - Straighten the horizon with one click when cropping (0.8, if it is simple).
- Subfolders as tiles in the grid ([#66](https://github.com/chidori-photo/chidori/issues/66)). The folder tree covers this for now.
- Statistics about the library ([#1169](https://github.com/nledford/chidori/issues/1169)): a window with totals, Pareto charts of keywords and folders, and a file-size histogram; more charts are still ideas.
- Show a Live Photo (a photo with a short video beside it) as one item. Today they are two ([decision 0001](decisions/0001-media-handling.md)).

---

## Biggest schedule risks

| Risk | Effect | Mitigation |
|---|---|---|
| Grid performance or AppKit learning curve | MVP slips by weeks | M0 spike tests it first, with fake data |
| NAS throughput for thumbnails and indexing | Slow first visits; long first index | Benchmark in M0; embedded previews; resumable jobs |
| SMB quirks (stalls, no change events, Unicode, case) | Hangs, false "missing" files | No NAS I/O on the main thread; rescans; NFC normalization; SMB test suite |
| Swift 6 strict concurrency errors | Lost evenings | Actors from the start; keep the domain pure |
| A macOS, Xcode or Homebrew update | SMB or AppKit behaves differently; videos silently lose their thumbnails without ffmpeg | After an update, run `just check` and the benchmarks, and look at a video; the app says once that ffmpeg is missing |
| Scope creep | Never reaching 0.8 | New ideas go to "Later" unless they replace something |
| Long breaks | Lost context | Short release notes and the decision log after each milestone |

## Decisions

### Made
- chidori gets commands that delete photos, videos and folders, from the NAS and from the catalog, by the maintainer on 2026-12-30: right after 0.3: [decision 0032](decisions/0032-deleting-photos-and-folders.md). Until then S1 said that it never deletes any.
- The catalog's schema stays. A fresh one would save a sixth of the space for a short time, and moving everything the user added is the riskiest step there is, by the maintainer on 2026-12-30: [decision 0031](decisions/0031-the-schema-stays.md).
- The promises of 0.3 and 0.4 keep only what they need. Exact copies, an own order for smart collections and the comfort of index jobs come in between or later, by the agent on 2026-12-29 with the maintainer's permission: [Summary](#summary).
- Until 1.0, changes that can lose or misplace what the user added get the full rigor, and what is only looked at doesn't; merges test what a change affects, by the maintainer on 2026-12-28: [decision 0029](decisions/0029-two-lanes-until-1-0.md).
- chidori needs no accessibility features, because it has one user, by the maintainer on 2026-12-28: [PRODUCT.md](../PRODUCT.md#readable-and-quick).
- One promise for each version from 0.2 to 0.8, and a standing permission to release each `0.x.0`, by the maintainer on 2026-12-27: [Summary](#summary). It replaces the plan with three large versions and the permission for 0.2.0 alone.
- Swift, with AppKit for the grid, filmstrip and trees and SwiftUI for panels.
- Chosen folders are checked before everything else, a photo that left them is only missing until its new folder is checked, and that check never counts as the daily one: [decision 0017](decisions/0017-folder-states-and-missing-files.md#chosen-folders).
- An event log says for half a year what chidori did and what was changed. It has a file of its own, and nothing depends on it, by the maintainer on 2026-12-29: [decision 0030](decisions/0030-event-log.md).
- chidori is under the MIT License, by the maintainer on 2026-12-29: anyone may fork it and make it the basis of a project of their own. Issues and pull requests from others aren't accepted, because he doesn't want to maintain what he doesn't need ([CONTRIBUTING.md](../CONTRIBUTING.md)). The license fits GRDB, which has the same one. What isn't his is listed in [licenses](licenses/README.md).
- State of the window lives in small parts, `AppModel` only connects them, and a test keeps it from growing: [decision 0028](decisions/0028-state-in-small-parts.md).
- SQLite through GRDB; catalog on the Mac's local SSD, never on the NAS.
- Hexagonal architecture with a pure core; one SwiftPM module per layer. Details in [docs/ARCHITECTURE.md](ARCHITECTURE.md).
- Unsandboxed app; no security-scoped bookmarks.
- Versions, local releases, and a separate catalog for development builds: [decision 0018](decisions/0018-versions-and-releases.md). The MVP is version 0.1.0.
- Liquid Glass for the toolbar, the sidebar and floating controls, with matte content below, requested by the maintainer: [decision 0020](decisions/0020-liquid-glass.md).
- Shuffle strategies that balance folders, dates, labels or kinds, requested by the maintainer ahead of the milestone order: [decision 0019](decisions/0019-shuffle-strategies.md), [plan](plans/shuffle.md). Its section 8, subfolders only in random order, is replaced by [decision 0022](decisions/0022-photos-in-subfolders.md). Since 2026-12-24 there is one shuffle seed for the whole app, so a reshuffle changes every folder, and since 2026-12-28 each launch makes a new one. Since 2026-12-27 the toolbar offers the five strategies themselves, and there are no presets.
- Photos of all subfolders in every sort order, with one switch for the whole app in the toolbar and the View menu, requested by the maintainer: [decision 0022](decisions/0022-photos-in-subfolders.md).
- Photos without a capture date get a separate Date Modified sort order instead of mixing file dates into Capture Date: [decision 0024](decisions/0024-date-modified-sort.md).
- Photo files are never modified ([S1](ARCHITECTURE.md#system-invariants)), and are deleted only when the user orders it ([decision 0032](decisions/0032-deleting-photos-and-folders.md), not built yet); no XMP; no user metadata imported from files (technical EXIF only: capture date, dimensions, orientation).
- On-demand thumbnails with a user-set cache cap.
- Moves and renames limited to the same volume.
- No offline browsing.
- After the roadmap review of 2026-12-22: the library holds phone photos for personal use, so there is no RAW support, keyword import, export of catalog data, or editing beyond rotate, flip and crop.
- Grid and Loupe view as in Lightroom Classic, without Compare and Survey. The keys are Lightroom's too, and Loupe view replaces Quick Look ([keyboard](design/keyboard.md)).
- Media types, supported formats and unsupported-file behavior: [decision 0001](decisions/0001-media-handling.md).
- Video metadata and poster frames: ffprobe/ffmpeg ([decision 0002](decisions/0002-video-metadata-backend.md)).
- Single root folder: [decision 0003](decisions/0003-single-root-folder.md).
- Ratings, color labels and keyword identity: [decision 0004](decisions/0004-labels-ratings-keywords.md).
- The user's own names for the color labels are in the catalog, and no two labels are called the same: [decision 0027](decisions/0027-own-names-for-color-labels.md). In the folder tree, only the tooltip says them, decided by the maintainer on 2026-12-28.
- Rejected is a rating and means "to be deleted later", decided by the maintainer on 2026-12-25: [decision 0025](decisions/0025-ratings-and-rejected-photos.md). It replaces two earlier decisions: no reject flag (2026-12-22), and a color label for such photos (2026-12-24). There are no other flags. Only photos and videos have ratings.
- How nested keywords are stored, follow their photos and can be undone: [decision 0021](decisions/0021-keywords-in-the-catalog.md). Only photos and videos have keywords, not folders, and nobody can add any to an unsupported file.
- A photo that no longer fits the filter after a change stays until the user updates the view, as in a smart collection: [decision 0021](decisions/0021-keywords-in-the-catalog.md#9-filtering-the-open-view), changed on 2026-12-27.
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
