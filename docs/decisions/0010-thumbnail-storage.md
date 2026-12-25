# 0010: Thumbnail storage

- **Status:** Accepted — 2026-12-20.
- **Decides:** the thumbnail storage open decision in [docs/ROADMAP.md](../ROADMAP.md) (domain invariant D18).

## Decision

- Thumbnails are a **disposable local cache**, stored as sharded files under the app's cache directory: `thumbs/<ab>/<cd>/<key>.jpg`, using the first four hex characters of the cache key hash.
- A **separate, disposable cache SQLite database** holds the cache index (key, item ID, version fields, file size, last access). It is never the live catalog and never included in catalog backups.
- Writes are atomic: write a temporary file and rename it into place. A missing or corrupt cache file is a cache miss and is regenerated, never served.
- The existing user-set size cap governs eviction: LRU eviction between high and low thresholds deletes files through the cache index, with batched access-time updates.
- **The user can empty the cache** (added 2026-12-25). `ThumbnailService` does it, which also writes and evicts, in the same small batches of files and entries, so that photos go on loading. Being cut short leaves a smaller cache that works, and nothing remembers to go on. A file that can't be deleted ends it, while an eviction drops the entry of such a file: with a folder that chidori may not write to, emptying would otherwise lose all entries and leave all files uncounted. The entries of the files deleted before it go, so that the space used is what is on the disk.
- **Removing a thumbnail deletes nothing else** (added 2026-12-25). If a folder is in its place, or a link or a file in the place of a folder above it, emptying and eviction leave that alone and drop the entry as if the thumbnail were gone, so neither tries it again; a link in the place of the file itself is deleted, but not what it leads to.
- **Nothing about the cache stops the app or needs the user** (added 2026-12-25). An index that is damaged, unreadable or from a newer version is deleted and made anew, at the start or once while chidori runs. This only ever touches `thumbnail-cache.sqlite` and the files SQLite keeps beside it, in the cache's own folder. A locked index or a full disk is not damage: nothing is deleted. If the whole cache folder is deleted while chidori runs, chidori makes that folder and a new index again, but never the folders above it.
- **A new index starts empty.** The thumbnail files it doesn't know are deleted in the background, except those shown again before their turn. The index remembers in `user_version` that this is done, so a cleanup that was cut short goes on at the next start. Links and files that aren't thumbnails are left alone. Each file is deleted by its name in the folder that was looked through, so a link or a folder that took its place meanwhile is left alone too.
- If the cache can't be used at all, chidori shows thumbnails without one until it is reopened, and the settings say so.

## Why

Sharded files avoid a multi-hundred-gigabyte blob table inside the catalog and keep backups small; deleting or losing the cache never risks user data, and directory sharding keeps each directory small even with millions of thumbnails.

Old files aren't taken into a new index, because their names don't say which photo they belong to. They aren't moved aside either: the files stay usable until their turn, and nothing that isn't chidori's gets moved with them.

## Known and accepted

The size cap counts file sizes, not the slightly larger space that files take on the disk.

Until the cleanup after a lost index is done, the cache can hold more than its limit.

Some files can stay uncounted for good, so the cache can hold more than its limit by their size: those newer than the index that never got an entry, for example because chidori crashed between the two, and all old ones on a disk that doesn't store when a file was made. Emptying the cache leaves them there too, because it goes by the index.

An index is replaced only once between two starts. If the new one fails too, thumbnails are shown but no longer kept until chidori is reopened. The settings say so when they are opened and find the index damaged, but nothing else does. After another error, such as a locked index, they show the last number they read.

Two copies of chidori that start at the same moment without an index can still delete each other's new, empty one. The copy that lost its index makes or opens another one, which uses up its one replacement.
