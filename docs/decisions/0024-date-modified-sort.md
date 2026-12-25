# 0024: Date modified as its own sort order

- **Status:** Accepted — 2026-12-25. Built, and measured in [date-modified-sort.md](../benchmarks/date-modified-sort.md).
- **Date:** 2026-12-25
- **Decides:** how photos and other files without a capture date get a useful place when sorting by date ([#437](https://github.com/chidori-photo/chidori/issues/437)).

## Context

- Edited, exported and downloaded photos often have no capture date because another program removed their Exif data. Sorted by capture date they all come at the end, ordered by filename, however different their files' dates are.
- Reading more Exif fields would not help: none of the checked files had a capture date in another field. Exif `DateTime` is no substitute, because it says when a program last changed the file.
- The catalog has every file's modification time from the NAS already (`modified_at`), so no photo has to be read again.
- A copied file's modification time can be the day it was copied, not the day it was taken. A file also has a modification time regardless of whether it has a capture date.

## Decision

### 1. Date Modified is a sort order of its own

Capture Date stays about capture dates only. Date Modified is added beside it, for every item, whether or not it has a capture date.

- **Capture Date never falls back to a file date.** It keeps its order: newest capture first, photos without one last, then canonical filename, folder path and ID.
- **Date Modified never mixes in capture dates.** Every photo, video and unsupported file sorts by its file's modification time, newest first, then canonical filename, folder path and ID.
- **No file date is stored or shown as a capture date.** The catalog already stores `modified_at` as the file's own time (D6 and [decision 0001](0001-media-handling.md)); this decision adds no column and changes no metadata. The order is always named "Date Modified" in the window, and VoiceOver says "Sorted by date modified". Anything in the window that later shows this date labels it as the file's date, never as the capture date.
- **The choice is kept** like the other stored sort orders, with raw value `dateModified` in the settings. An older version that doesn't know it falls back to Filename.

### 2. The order

| Sort order | Compared in this order |
|---|---|
| Filename | Canonical name, the folder's canonical path, item ID |
| Capture Date | Newest capture date first, missing capture dates last, then as for Filename |
| Date Modified | Newest file modification time first, then as for Filename |
| Date Added | Newest date added first, then as for Filename |

- `FolderSort` in the domain is the reference and SQLite sorts the same way, as for the other orders ([decision 0022, section 2](0022-photos-in-subfolders.md#2-the-order)).
- Every indexed item has a modification time, so this order has no last group for missing dates. A folder of 10,000 photos shows the newest files first, including the photos without capture dates.
- **With subfolders shown,** the same order applies to the whole population, sorted by SQLite with no new index over the whole library ([decision 0022, section 3](0022-photos-in-subfolders.md#3-sqlite-sorts-without-a-new-index)). A sorted ordering session refreshes this order like the others: a photo whose file changes its modification time moves to its new place.

### 3. A folder index for Date Modified

Sorting a single folder by the other stored orders reads only a covering folder index. Date Modified gets the same: migration `v12_sort_by_date_modified` adds

```sql
CREATE INDEX idx_media_items_folder_modified_at
ON media_items (folder_id, modified_at DESC, canonical_name)
```

- The migration adds only an index; every row, label, keyword and other index stays as it is.
- Measured on synthetic data in [date-modified-sort.md](../benchmarks/date-modified-sort.md): with 3,500,000 photos, sorting a 10,000-photo folder takes 1.3 ms with the index and 2.7 ms without it, where SQLite reads the folder's name index and sorts its rows. Building the index on 3,500,000 photos took 4.4 s, of which 0.8 s was processor time, and added 114 MB to the narrow synthetic table, the same order of magnitude as one of the indexes [decision 0022](0022-photos-in-subfolders.md) compared. The index avoids a temporary sort and keeps this folder at least as fast as the other stored orders.

### 4. Shuffle and other date uses keep capture dates

- **Balancing a shuffle by capture year, month or day still groups by capture date only.** Photos without a capture date remain in their own "No date" group; their file modification dates don't put them in a year group. Date Modified is not a shuffle grouping criterion.
- **Smart collection date rules** continue to use capture dates. A photo without one is in no capture-date range, as [decision 0023](0023-smart-collections.md) states.

## What this gives up

- **A file's modification date may be the day it was copied or exported.** Sorting by Date Modified is therefore a file-date order, not a claim about when the photo was taken. This is why it stays separate from Capture Date and why the window names the order.
- **One more folder index** takes about 100 MB for 3,500,000 photos and has to be updated when a file's modification time is saved during indexing or rescanning.

## Alternatives not chosen

- **Use `modified_at` inside Capture Date as a fallback.** Copy dates would land in the middle of the real capture timeline, and the window could not show which date put a photo where without marking every affected photo. It would also silently merge two kinds of date that the catalog is careful to keep apart.
- **Only fall back by default for photos without a capture date.** It would still mix two date meanings in one order, and the same photo could move between meanings on a rescan that finds a capture date.
- **Store the modification date as a capture date when there is none.** That would destroy the difference between when a photo was taken and when its file changed, and violate the rule that only capture metadata is stored as a capture date.
- **Read more metadata fields or Exif `DateTime`.** Checked files had no capture date in other fields, and `DateTime` records when a program changed the file, not when the photo was taken.
- **A new column for the file date.** The catalog already stores `modified_at`, including the update on rescan.
