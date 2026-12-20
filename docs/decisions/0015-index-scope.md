# 0015: Explicit index scope instead of a Lightroom-style import

- **Status:** Accepted — 2026-12-20.
- **Date:** 2026-12-20
- **Decides:** how the MVP controls the amount of NAS content indexed at one time, before the M1 schema and indexer are built.

## Context

An import workflow like Lightroom Classic's does not fit chidori: originals stay on the NAS, are never copied, moved or converted, and there is only one root folder per catalog (decision [0003](0003-single-root-folder.md)).

However, M0 measured SMB indexing throughput at roughly 305 files/s for a cold serial directory listing (and much slower with per-file metadata). A full 3.5M-file initial index can take hours. Without a way to bound the first indexing job, the user would wait a long time before browsing anything and would have little control over how much NAS work starts at once.

## Decision

Add a lightweight **index-scope** step to "Add root folder". It is not an import: no file is copied, moved, renamed or converted.

1. **Single root, explicit scope.** "Add root folder" still sets the catalog's one root. Afterward the user chooses either **Index everything** or one or more folders/subtrees to index first. Selecting a folder covers that folder and its descendants.
2. **Only selected folders are indexed.** Indexing does not silently expand to unselected folders. When the selected scope finishes, the indexer becomes idle; the user can index another folder or choose **Index remaining** later. The whole library can still be indexed by selecting everything.
3. **Unindexed folders stay visible.** The folder tree shows discovered folders outside the scope with an explicit **Not indexed** state. Opening one shows that state and an **Index folder** action; it does not silently start a long indexing job.
4. **Partial results are browsable and resumable.** Indexed folders and media items are usable while the selected scope is still running. Progress and coverage show what is indexed, what is queued or not indexed, and an estimate of remaining work.
5. **Coverage is honest.** Until the whole root is indexed, counts, search, filters and smart collections cover only indexed folders and must say so (for example, a partial-coverage indicator). An unindexed folder is never presented as an empty indexed folder.
6. **Folder-level state.** Each folder records an index state: `notIndexed`, `indexing`, `indexed` or `stale`. Legal transitions are `notIndexed → indexing`; `indexing → indexed` (completed) or `stale` (interrupted with partial results); `indexed → indexing` (rescan) or `stale` (external changes); and `stale → indexing` (resume or reindex). Volume online/offline is a separate volume state.

This is a smaller product surface than a Lightroom import workflow: no source cards, no destination organization, no preview-before-import grid, no copy/convert step. It only chooses and tracks indexing scope.

## Invariant

D19 in [docs/ARCHITECTURE.md](../ARCHITECTURE.md) makes coverage explicit: every folder has an index state, media items are created only by the Indexer while a folder is in scope, and unindexed folders are never shown as indexed empty folders.

## Consequences

- The M1 schema needs folder index state and enough scope/queue state for resumable indexing.
- The M1 indexer accepts an index scope, works only within it, and can be queued again for remaining folders.
- M1/M3 UI needs visible index states, an **Index folder / Index remaining** action, and a partial-coverage indicator wherever counts or results could otherwise look complete.
- The M1 exit criterion still requires a full index of the real library to complete, survive interruption and pick up changes; the scope workflow only lets the user browse usefully sooner and control when the rest is indexed.
- Still no file copy/move import, no XMP and no metadata imported from files.
