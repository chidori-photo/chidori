# 0012: Thumbnail cache invalidation

- **Status:** Accepted — 2026-12-20.
- **Decides:** the thumbnail cache key and invalidation open decision in [docs/ROADMAP.md](../ROADMAP.md) (domain invariant D18).

## Decision

- Cache keys are **immutable and versioned**: a hash of the cache/spec version (format, max pixel size, quality, renderer version) plus file identity (volume ID, normalized path, file size, modification time) and the item's edit version (fixed for unedited items; incremented by edits in v0.4).
- Any change produces a **new key and a new file**. Existing entries are never overwritten in place; unreferenced entries are reclaimed by LRU eviction.
- Corrupt or missing files are cache misses and are regenerated. Rescans and external changes update file identity and therefore the key; moves and renames change the path and therefore the key; edits change the edit version and therefore the key.
- No eager invalidation sweep is required: old entries simply age out under the cache cap.

## Why

Content-addressed, immutable entries eliminate stale-thumbnail bugs by construction. Readers never see a partially written file, and a failed or interrupted write leaves the old entry untouched.
