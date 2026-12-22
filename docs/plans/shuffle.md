# Plan: controlled shuffle

Requested by the maintainer on 2026-12-22, ahead of the roadmap's order. The design is [decision 0019](../decisions/0019-shuffle-strategies.md). Each phase is one pull request, or two where noted, that starts with a failing `test:` commit. A box is checked when its change is merged. This file is deleted when the last phase lands.

## How it fits the code

| Part | Today | Change |
|---|---|---|
| Randomness | `SplitMix64` in `ChidoriDomain/Browsing` | Reused; unbiased numbers in a range added |
| Sorting | `FolderSortOrder`, `FolderSort`, `mediaItemIDs(inFolder:sortedBy:)` | Filename and dates unchanged; `.random` becomes a shuffle with a configuration |
| Order of the grid | `MediaIDSnapshot`, complete and immutable | Unchanged: a shuffle produces one |
| Paging | `GetMediaItems`, by ID from the snapshot | Unchanged for one folder; checks on the folder must allow subfolders |
| Late results | `selectionGeneration`, `sortRevision`, `loadGeneration` | Reused, plus cancellation |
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

- [ ] Read a population with its groups in one query, for a folder or its whole subtree
- [ ] Rough measurement from the catalog to the grid with 1,000,000 and 3,500,000 items, before building the rest
- [ ] Establish a session, and keep its order while items come and go
- [ ] Notice changes by comparing items, not counts, in every folder of the population
- [ ] Balance again when indexing ends
- [ ] Seeds per folder in the catalog
- [ ] Cancellation
- [ ] Remove the ordering by stored random keys: its index, the reshuffle writes and their contract tests; D12, decision 0008, the decision log and `sort-order.feature` follow (second pull request)

## Phase 6: Browser

- [ ] Shuffle the photos of all subfolders, as a shuffle setting
- [ ] Keep the main actor free with a large population: `itemPositionCache`, `showReadItems` and the memory of loaded items
- [ ] Shuffle settings: only those that apply to the chosen strategy
- [ ] Reshuffle, and entering a seed
- [ ] Presets: built-in and named
- [ ] Progress and errors, keyboard, VoiceOver, previews
- [ ] Other sort orders unchanged

## Phase 7: Finish

- [ ] Benchmark from the catalog to the grid with 1,000,000 and 3,500,000 items
- [ ] Results in `docs/benchmarks/shuffle.md`
- [ ] PRODUCT.md, ROADMAP.md, glossary and Swift guide describe what was built

## Assumptions

- Kind (photo, video, unsupported) stands for "file type". The catalog has no field for the file format.
- The population is what the browser shows today, so it includes missing items, at the end.
- Shuffling across subfolders is needed for grouping by folder and wasn't planned as such. It doesn't replace the subfolder rows of #66.

## Open questions

- Can the grid show the whole library at once? In a prototype, building the position map took 88 ms and merging a page of details 184 ms for 3,500,000 items, both on the main actor today. If phase 5's measurement shows that it can't, subfolders are offered up to a stated number of items.
