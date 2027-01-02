# chidori roadmap

What each version of chidori promises, when it is done, the risks, and the decisions behind it all. See [PRODUCT.md](../PRODUCT.md) for what chidori is and isn't.

## Assumptions
- **No dates.** Development started on 2026-12-20 and has moved much faster than the first estimates, so there are no weeks here. What takes calendar time are the steps only the maintainer can do, listed below.
- **Each release includes its own testing and bug fixing.**

### Steps only the maintainer can do
- Try each new part of the window by hand.
- Use chidori and say what is wrong or missing ([#267](https://github.com/nledford/chidori/issues/267)). No version waits for that.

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
| **1.0** | All of it, and I trust it |

**Why this order:** once LightCraft is gone, keywords and labels exist only in chidori, so protecting them comes before finding more with them. Files on the NAS change only after that, and first by renaming, which needs the same safety as moving but can break less. Editing is the most self-contained part, so it comes last. The issues of each version are in [GitHub's milestones](https://github.com/chidori-photo/chidori/milestones).

**Releases:** the maintainer allowed the agent on 2026-12-27 to release each `0.x.0` with `just release` without asking again, once its promise holds. The release comes from a clean, up-to-date `main` whose checks pass, without unfinished or unreviewed work that belongs to it, and with a fresh backup of the catalog if the version changes it. Its report says what the version includes, what is still open and why it was ready. The versions in between need his approval each time.

---

## MVP: Browse and keyword
**Goal:** use chidori every day to give photos keywords and find them again, without fear of losing that work. (done)

Released as 0.1.0 on 2026-12-24. Since then, the whole library was indexed, a backup was restored ([#70](https://github.com/nledford/chidori/issues/70)), and keywords can be renamed, moved and deleted. Still open:
- Feedback from daily use ([#267](https://github.com/nledford/chidori/issues/267)), which holds up no version.
- Small things in keywords, undo and the filter ([#323](https://github.com/nledford/chidori/issues/323)).

Until 2026-12-23 the plan had the milestones M0 to M5, which older documents still name. The issues of each version are in [GitHub's milestones](https://github.com/nledford/chidori/milestones), and [Up next](https://github.com/nledford/chidori/issues/243) has the order of work. Benchmarks are in [docs/benchmarks/](benchmarks/).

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
- An event log says what chidori did ([#1150](https://github.com/nledford/chidori/issues/1150); built for labels, ratings, keywords and changed folders, checks and backups are still missing).
- Changes outside chidori are noticed soon, also the first ones of a check ([#1180](https://github.com/nledford/chidori/issues/1180)), and I can say which folder to check first ([#630](https://github.com/chidori-photo/chidori/issues/630), [#637](https://github.com/chidori-photo/chidori/issues/637), done).
- The rest about outages of the NAS ([#113](https://github.com/chidori-photo/chidori/issues/113), [#395](https://github.com/chidori-photo/chidori/issues/395), [#535](https://github.com/chidori-photo/chidori/issues/535)).
- **Exit:** renamed folders and replaced files in a test folder on the NAS lose nothing. A changed folder is noticed within minutes. A real outage and a stall cause no hang and no false "missing".

## After 0.3: deleting
In the versions between 0.3 and 0.4, decided by the maintainer on 2026-12-30 ([#1226](https://github.com/nledford/chidori/issues/1226), [decision 0032](decisions/0032-deleting-photos-and-folders.md)).
- Delete the rejected photos of a view from the NAS and from the catalog, then selected photos, and folders last.
- It waits for the protection of labels in 0.3, because both change how checks work.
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

## 1.0: all of it, and I trust it
**Goal:** everything from 0.3 to 0.8 works together, one-click fixes and cropping included. No new features.
- The steps back to full rigor in [decision 0029](decisions/0029-two-lanes-until-1-0.md#back-to-full-rigor).
- **Exit:** as that decision says.

## Later (not scheduled)
- Find exact copies ([#546](https://github.com/chidori-photo/chidori/issues/546)). All files stay in place.
- **Analyzing photos on the Mac,** with Apple's Vision framework and never in the cloud. chidori only suggests; it saves nothing the user hasn't accepted. In this order:
  - Suggest keywords for untagged photos ([#273](https://github.com/chidori-photo/chidori/issues/273)).
  - Find photos by the text in them, such as signs, receipts and screenshots.
  - Show nearly identical photos as a group, so that they can be tagged together.
  - Straighten the horizon with one click when cropping (0.8, if it is simple).
- Subfolders as tiles in the grid ([#66](https://github.com/chidori-photo/chidori/issues/66)). The folder tree covers this for now.
- Statistics about the library ([#1169](https://github.com/nledford/chidori/issues/1169)): a window with totals, charts of keywords and folders, and file-size histograms; more charts are still ideas.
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
- A folder that got another name outside chidori keeps its label and everything in it: a check compares names, sizes and times, and reads only photos with a label, a rating or keywords. Until it is decided, for a day at most, both names wait, by the agent on 2027-01-01 for [#643](https://github.com/nledford/chidori/issues/643): [decision 0017](decisions/0017/missing-files.md#renamed-folders).
- Until 0.5, the data lane has a critical and a standard part, and the changed files decide which, by the maintainer on 2027-01-02 ([#1505](https://github.com/nledford/chidori/issues/1505)): [decision 0029](decisions/0029-two-lanes-until-1-0.md#faster-until-05).
- Connect has macOS connect the share of the library, which alone asks for and keeps the password, in place of Check Volume Again, by the agent on 2027-01-01 finishing [#1456](https://github.com/nledford/chidori/issues/1456): [decision 0035](decisions/0035-connecting-the-volume.md).
- 1.0 comes after 0.8 and includes one-click fixes and cropping, and no version waits for two weeks of daily use, by the maintainer on 2027-01-01 ([#1417](https://github.com/nledford/chidori/issues/1417)).
- Compiler warnings fail the build, and `swift format lint` stays out of the checks, by the agent on 2026-12-31 finishing [#86](https://github.com/nledford/chidori/issues/86): [decision 0034](decisions/0034-warnings-as-errors-and-swift-format.md).
- Mutation testing stays a check the author runs by hand, not part of `just merge`, by the agent on 2026-12-31 finishing [#13](https://github.com/nledford/chidori/issues/13): [decision 0033](decisions/0033-mutants-stay-by-hand.md).
- chidori gets commands that delete photos, videos and folders, from the NAS and from the catalog, by the maintainer on 2026-12-30: right after 0.3: [decision 0032](decisions/0032-deleting-photos-and-folders.md). Until then S1 said that it never deletes any.
- The catalog's schema stays. A fresh one would save a sixth of the space for a short time, and moving everything the user added is the riskiest step there is, by the maintainer on 2026-12-30: [decision 0031](decisions/0031-the-schema-stays.md).
- The promises of 0.3 and 0.4 keep only what they need. Exact copies, an own order for smart collections and the comfort of index jobs come in between or later, by the agent on 2026-12-29 with the maintainer's permission: [Summary](#summary).
- Until 1.0, changes that can lose or misplace what the user added get the full rigor, and what is only looked at doesn't; merges test what a change affects, by the maintainer on 2026-12-28: [decision 0029](decisions/0029-two-lanes-until-1-0.md).
- chidori needs no accessibility features, because it has one user, by the maintainer on 2026-12-28: [PRODUCT.md](../PRODUCT.md#readable-and-quick).
- One promise for each version from 0.2 to 0.8, and a standing permission to release each `0.x.0`, by the maintainer on 2026-12-27: [Summary](#summary). It replaces the plan with three large versions and the permission for 0.2.0 alone.
- Swift, with AppKit for the grid, filmstrip and trees and SwiftUI for panels.
- Chosen folders are checked before everything else, a photo that left them is only missing until its new folder is checked, and that check never counts as the daily one: [decision 0017](decisions/0017/chosen-folders.md#chosen-folders).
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
