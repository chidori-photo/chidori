# 0010: Thumbnail storage

- **Status:** Accepted — 2026-12-20.
- **Decides:** the thumbnail storage open decision in [docs/ROADMAP.md](../ROADMAP.md) (domain invariant D18).

## Decision

- Thumbnails are a **disposable local cache**, stored as sharded files under the app's cache directory: `thumbs/<ab>/<cd>/<key>.jpg`, using the first four hex characters of the cache key hash.
- A **separate, disposable cache SQLite database** holds the cache index (key, item ID, version fields, file size, last access). It is never the live catalog and never included in catalog backups.
- Writes are atomic: write a temporary file and rename it into place. A missing or corrupt cache file is a cache miss and is regenerated, never served.
- The existing user-set size cap governs eviction: LRU eviction between high and low thresholds deletes files through the cache index, with batched access-time updates.

## Why

Sharded files avoid a multi-hundred-gigabyte blob table inside the catalog and keep backups small; deleting or losing the cache never risks user data, and directory sharding keeps each directory small even with millions of thumbnails.

## Known and accepted

The size cap counts file sizes, not the slightly larger space that files take on the disk.
