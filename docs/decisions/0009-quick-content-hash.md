# 0009: Quick content hash and duplicate content

- **Status:** Accepted — 2026-12-20. [Decision 0017](0017-folder-states-and-missing-files.md) replaces when items are provisional and how they are matched: across the whole library, and also for items created by index jobs.
- **Decides:** the quick content hash strategy open decision in [docs/ROADMAP.md](../ROADMAP.md) (domain invariant D17).

## Decision

- **Duplicates are distinct media items.** Identical content at different paths gets separate IDs and paths; never collapse or merge items by content. The content fingerprint is nullable and not unique.
- **Quick fingerprint:** file size plus a SHA-256 hash (CryptoKit) over at most three 64 KiB samples — head, middle and tail, or the whole file when it is smaller. At most about 192 KiB is read per candidate.
- **Computed lazily:** never during the initial full index or a folder-open rescan. Photos are read right after they are labeled ([decision 0017](0017-folder-states-and-missing-files.md#fingerprints-for-labeled-and-keyworded-photos)). Scheduled rescans backfill missing fingerprints for present items and hash new or provisional paths for rename/move matching, and read labeled or keyworded photos again that look like another one to a listing ([twins](0017-folder-states-and-missing-files.md#twins)); the catalog check of 0.5 may also hash. Prefilter candidates by file size first and run off the main thread.
- **Deferred folder-open reconciliation:** a folder-open rescan never blocks on hashing and creates fingerprintless provisional items for new paths. A later scheduled rescan hashes those provisional items, atomically reconciles unambiguous one-to-one matches with missing items (removing the provisional row), and clears the provisional flag when no match exists.
- **Unambiguous matches only:** auto-adopt a rename or move only when the match is one-to-one (one missing candidate and one new path with the same fingerprint). When duplicate content makes the match ambiguous, leave the old items missing and index the new paths as new items; 0.6 relink resolves them manually.

## Why

Content hashing is only useful to recognize an item that moved, or to tell two photos apart that look alike to a listing, not to decide identity. Limiting reads to sampled ranges keeps rescans cheap over SMB, and refusing ambiguous matches guarantees duplicate-content files are never silently reassigned.
