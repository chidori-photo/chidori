# 0012: Thumbnail cache invalidation

- **Status:** Accepted — 2026-12-20. Amended 2026-12-25: an entry belongs to one item ([#513](https://github.com/chidori-photo/chidori/issues/513)).
- **Decides:** the thumbnail cache key and invalidation open decision in [docs/ROADMAP.md](../ROADMAP.md) (domain invariant D18).

## Decision

- Cache keys are **immutable and versioned**: a hash of the cache/spec version (format, max pixel size, quality, renderer version) plus file identity (volume ID, normalized path, file size, modification time) and the item's edit version (fixed for unedited items; incremented by edits in v0.4).
- Any change produces a **new key and a new file**. Existing entries are never overwritten in place; unreferenced entries are reclaimed by LRU eviction.
- Corrupt or missing files are cache misses and are regenerated. Rescans and external changes update file identity and therefore the key; moves and renames change the path and therefore the key; edits change the edit version and therefore the key.
- **An entry belongs to one item.** Two photos with the same size and time that swap places also swap keys, so the key alone would show each other's picture for good ([decision 0017](0017-folder-states-and-missing-files.md#twins)). The cache index knows for which item each entry was made. For any other item it is a miss: the entry is removed, and a new one is made. A photo gets another item than the one that was in its place before, or keeps its own when it moves, so the ID is enough. `LargePhotos` compares the item in the same way for photos in memory.
- **With one exception, whose pictures are removed at once.** If the user gives the first label or keyword to an item in whose place a twin is, the item stands for that twin from then on ([decision 0017](0017-folder-states-and-missing-files.md#twins)). Its ID, path, size and time stay the same. So before the catalog saves that, the indexer has the thumbnail and the photos in memory removed (`forgetPictures`), and the window drops the ones it shows. If a cell asks for the thumbnail in between, it is made from the file, which is the right one already.
- **What this costs:** if a moved photo was seen in its new place before chidori recognized it, its thumbnail is made once more, because the new item it had until then is gone. Putting the item into the key itself would have thrown away all thumbnails.
- If the cache index was lost, a thumbnail file is taken for that of the item that asks first, as before.
- No eager invalidation sweep is required: old entries simply age out under the cache cap.

## Why

Immutable entries whose key changes with the file eliminate nearly all stale-thumbnail bugs by construction. The item covers the rest. Readers never see a partially written file, and a failed or interrupted write leaves the old entry untouched.
