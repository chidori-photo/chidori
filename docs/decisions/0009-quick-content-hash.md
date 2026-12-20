# 0009: Quick content hash and duplicate content

- **Status:** Accepted — 2026-12-20.
- **Decides:** the quick content hash strategy open decision in [docs/ROADMAP.md](../ROADMAP.md) (domain invariant D17).

## Decision

- **Duplicates are distinct media items.** Identical content at different paths gets separate IDs and paths; never collapse or merge items by content. The content fingerprint is nullable and not unique.
- **Quick fingerprint:** file size plus a SHA-256 hash (CryptoKit) over at most three 64 KiB samples — head, middle and tail, or the whole file when it is smaller. At most about 192 KiB is read per candidate.
- **Computed lazily:** only during rescan matching of missing items against new paths, or the v0.3 catalog check — never during the initial full index. Prefilter candidates by file size first and run off the main thread.
- **Unambiguous matches only:** auto-adopt a rename or move only when the match is one-to-one (one missing candidate and one new path with the same fingerprint). When duplicate content makes the match ambiguous, leave the old items missing and index the new paths as new items; v0.3 relink resolves them manually.

## Why

Content hashing is only useful to recognize an item that moved, not to decide identity. Limiting reads to sampled ranges keeps rescans cheap over SMB, and refusing ambiguous matches guarantees duplicate-content files are never silently reassigned.
