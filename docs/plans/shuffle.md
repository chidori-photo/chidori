# Plan: controlled shuffle

Requested by the maintainer on 2026-12-22, ahead of the roadmap's order. The design is [decision 0019](../decisions/0019-shuffle-strategies.md). Each phase is one pull request, or two where noted, that starts with a failing `test:` commit. A box is checked when its change is merged. This file is deleted when the last phase lands.

## How it fits the code

| Part | Today | Change |
|---|---|---|
| Randomness | `SplitMix64` in `ChidoriDomain/Browsing` | Reused; unbiased numbers in a range added |
| Sorting | `FolderSortOrder`, `FolderSort`, `mediaItemIDs(inFolder:sortedBy:)` | Filename and dates unchanged; `.random` becomes a shuffle with a configuration |
| Order of the grid | `MediaIDSnapshot`, complete and immutable | Also says whether subfolders are included; a shuffle produces one |
| Paging | `GetMediaItems`, by ID from the snapshot | `Population.includes` says which items belong to the view, with or without subfolders |
| Late results | `selectionGeneration`, `sortRevision`, `loadGeneration` | Reused; `OrderingSessions` cancels older requests and numbers its results |
| Settings | `FolderSortPreferenceStore` | Same pattern for the configuration and presets |

## Phase 1: Specification

- [x] Read the browsing, sorting and paging code
- [x] Decision record with semantics, guarantees and limits
- [x] Independent review of the design
- [x] Glossary terms in `docs/ARCHITECTURE.md`
- [x] Scenarios in `features/browsing/shuffle.feature`

## Phase 2: Uniform shuffle (`ChidoriDomain`)

- [x] Unbiased random numbers in a range, with fixed expected values
- [x] Shuffle input that sorts items and groups first and refuses repeated IDs
- [x] Shuffle configuration that can't hold an invalid combination
- [x] Uniform shuffle: every item once, reproducible, position frequencies

## Phase 3: Groups and stratified shuffle (`ChidoriDomain`)

- [x] Groups per criterion, including items without a value
- [x] Exclusive assignment for overlapping groups
- [x] Stratified shuffle: rounds, exhausted groups, no bias by group order

## Phase 4: The other strategies (`ChidoriDomain`)

- [x] Weighted: both ends, values between them, many groups
- [x] Distributed: spacing guarantees
- [x] Hierarchical: branches, own items, empty branches, deep trees, cycles refused
- [x] Limit on runs
- [x] Missing items at the end
- [x] Generated cases for the rules all strategies share
- [x] Golden orders for algorithm version 1
- [x] Benchmark with 1,000 to 1,000,000 items, balanced and skewed

## Phase 5: Sessions and the catalog (`ChidoriServices`, `ChidoriPersistence`)

- [x] Rough measurement from the catalog to the grid with 1,000,000 and 3,500,000 items, before building the rest
- [x] Read a population with its groups in one query, for a folder or its whole subtree
- [x] Establish a session, and keep its order while items come and go
- [x] Notice changes by comparing items, not counts, in every folder of the population
- [x] Balance again when indexing ends
- [x] Seeds per folder in the catalog
- [x] Cancellation
- [ ] Remove the ordering by stored random keys: its index, the reshuffle writes and their contract tests; D12, decision 0008, the decision log and `sort-order.feature` follow (second pull request, after the browser uses the new order in phase 6)

### What the measurement found

- The grid can show 3,500,000 photos, so there is no upper limit. `NSCollectionView` and its layout stay as they are.
- Two things kept the main thread busy, and neither is about shuffling. Loaded items are sorted again for every page, and each new order builds a map of all positions: up to 349 ms with 100,000 items loaded. A store of loaded items by ID, with a limit, replaces both. That is [#137](https://github.com/chidori-photo/chidori/issues/137).
- Placeholder symbols are drawn anew for every cell, in small folders too. Drawing each once roughly halves the work of scrolling.
- With both fixed, no step at 3,500,000 photos needs more than about 40 ms of the main thread at once.
- A first order takes long enough at this size to need a progress display. `just bench-shuffle-sessions` measures it.

## Phase 6: Browser

In this order, because each step needs the ones before it:

- [x] Draw each placeholder symbol once
- [x] Keep loaded items in a store by ID with a limit, shared by the model and both views, in place of `itemPositionCache` and the sorting in `showReadItems` (#137). It must never drop the selected or a visible photo
- [x] Show the order of `OrderingSessions`: `start` for every new view, `refresh(.whileIndexing, of:)` for polls, `refresh(.indexingEnded, of:)` once when a run ends or is paused, `refresh(.afterChanges, of:)` after a rescan, and `close` before another sort order or folder is shown. For another strategy or a reshuffle, cancel the old task and call `start`; the seed of an unfinished reshuffle is taken over. The Cancel button calls `cancel()`, because canceling only the task keeps that seed for the next `start`. Show an update only if its revision is higher than the one shown. `close` returns a revision that counts as shown from then on, so this one rule drops every late result
- [x] Let `flushQueuedItemLoads` accept what `Population.includes` accepts
- [x] Shuffle the photos of all subfolders, as a shuffle setting. The header says so, and the selected photo says which subfolder it is in
- [x] Progress and errors, with a way to cancel
- [x] Shuffle settings: only those that apply to the chosen strategy
- [x] Reshuffle, and entering a seed
- [x] Presets: built-in and named
- [x] Keyboard, VoiceOver, previews
- [x] Other sort orders unchanged

How it works in the app is in `AppModel+RandomOrder.swift`. What it settles beyond the decision:

- **With subfolders, only the end of a job balances the order.** A folder on its own is balanced once it is done, even if the job goes on elsewhere.
- **A folder that takes long to shuffle** shows the progress in place of its photos. Canceling returns to the folder from before. After launch there is none, so the folder is then sorted by filename until the next launch or choice.
- **Balancing after indexing has no progress and can't be canceled,** because the photos stay usable meanwhile.
- **Not checked by hand yet:** the menu, the settings sheet, Escape and VoiceOver in the real window.

The app no longer reads or writes stored random keys to order photos. What the second pull request of phase 5 can remove:

- `ReshuffleFolderOrder` and `RandomKeyAssignment`
- `CatalogWriter.applyRandomKeys`, in the catalog and the test fakes, and `CatalogError.invalidRandomKeyAssignment`
- Ordering by `.random` in `FolderSort.sorted`, `mediaItemIDs(inFolder:sortedBy:)`, `GetFolderContents`, `GetFolderIDSnapshot` and `GetFolderContentsPage`. `FolderSortOrder.random` itself stays as the user's choice
- The index `idx_media_items_folder_random_key`. The library-wide one stays for the connection check
- Their tests, the scenarios about random keys in `sort-order.feature`, and the text of D12 and decision 0008

Decoding thumbnails while scrolling fast ([#140](https://github.com/chidori-photo/chidori/issues/140)) still blocks the main thread for more than 50 ms now and then. It isn't part of this plan, but scrolling isn't smooth before it is done.

## Phase 7: Finish

- [ ] Benchmark from the catalog to the grid with 1,000,000 and 3,500,000 items
- [ ] Results in `docs/benchmarks/shuffle.md`
- [ ] PRODUCT.md, ROADMAP.md, glossary and Swift guide describe what was built

## Assumptions

- Kind (photo, video, unsupported) stands for "file type". The catalog has no field for the file format.
- The population is what the browser shows today, so it includes missing items, at the end.
- Shuffling across subfolders is needed for grouping by folder and wasn't planned as such. It doesn't replace the subfolder rows of #66.

## Open questions

- Can the grid show the whole library at once? Building the position map and merging a page of details took too long for 3,500,000 items, and both are gone (#137). If phase 5's measurement still shows that it can't, subfolders are offered up to a stated number of items.
