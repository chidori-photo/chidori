# The catalog's schema and its migrations

Part of [decision 0017](../0017-folder-states-and-missing-files.md#decision), sections 7 and 8. Of section 8, only the migration that split labeled items is here; the one for twins is [with them](twins.md#twins).

## 7. Schema

| Table | Change | Used by |
|---|---|---|
| `folders` | `last_checked_at` | #112, #113, #119 |
| `folders` | `failure`: `permissionDenied`, `unreadable`, `timedOut`; only with `notIndexed` or `stale` | #103 |
| `folders` | `is_missing`: never for the root; only with `notIndexed` or `stale` | #108 |
| `folders` | `subfolders_known` | #158 |
| `folders` | `is_chosen` | #170 |
| `index_jobs` | `is_automatic` | #170 |
| `folders`, `media_items` | `other_name`: the second spelling | #104 |
| `media_items` | the name is unique per folder only among items that aren't missing | #108, #109 |
| `media_items` | index on `file_size`, to find matches | #109, #128 |
| `media_items` | `replaced_size`, `replaced_hash`, `replaced_modified_at` and `replaced_capture_date`, all or none, with an index: the earlier photo of a replaced one. Removed again by [section 8](#the-migration) | #109 |
| `media_items` | index on `file_size` and `quick_hash` of present provisional items with a fingerprint, in migration `v8_items_to_match`. It replaces the index of all provisional items, which would have an entry for nearly every photo after a first index | #455 |
| `volumes` | `last_rescan_at` | #111, #112 |

Except for the index of #455, these are part of the catalog's first migration. #103 added them as migration v8, on top of seven that were never released. [#177](https://github.com/chidori-photo/chidori/issues/177) replaced all eight with a single one. Since then an item stores only its name, and takes its path and volume from its folder, so a new spelling of a folder changes no item.

**It starts with a new catalog.** Older ones are refused without changing them, and are deleted, as #102 describes. Their folders have no last check and their items aren't provisional, so rescans and matching would skip them.

Tested on synthetic catalogs: SQLite accepts the changes and refuses the forbidden combinations. With 1 million items, finding 20,000 moved files among 50,000 provisional ones took 0.9 s. That was before #455, and with few provisional items; `just bench-move-matching` measures 3,500,000 of them.

#109 added the replaced-fingerprint columns and the indexes for replaced fingerprints and provisional items in migration `v4_move_matching`. Both indexes are gone again, since `v5_one_photo_per_item` and `v8_items_to_match`. #170 added its own columns with an index on chosen folders, and renamed the migration to `v1_chosen_folders`. Version 0.0.1 was released with it, so it stays as it is, and later changes are migrations of their own ([decision 0018](../0018-versions-and-releases.md)).

Migration `v10_missing_folder_contents` changes no table. Up to catalog 9, something could be saved as present inside a missing folder, for example a subfolder from a late listing. The migration marks everything inside missing folders as missing, at any depth, just as if the folder had gone missing now ([#509](https://github.com/chidori-photo/chidori/issues/509)). Labels, keywords, fingerprints and dates stay, so these photos come back with their folder like any others. Without it, every scheduled rescan of such a catalog could fail, because the catalog refuses to save a photo in a missing folder.

## The migration

`v5_one_photo_per_item`. Releases up to 0.0.9 have catalog 4, in which a labeled item can remember an earlier photo.

- **Such an item can always be split,** because its label belongs to the photo it remembers: changing the label makes it forget that photo, and only labeled items remember one. It becomes a missing item for that photo, with its ID and label. The file that is there now gets a new item with its details and without a label, which the next scheduled rescan compares.
- If the earlier photo was only the same one with a corrected date, its label is on the missing item afterwards. The maintainer doesn't correct dates.
- **Nothing else changes.** A label that already stayed with another photo for good, because the old one had no fingerprint or no date, can't be told from a right one. It stays where it is.

```sql
DROP INDEX idx_media_items_replaced;

-- Items that show another photo than the one their label is for.
CREATE TEMP TABLE replaced AS
SELECT * FROM media_items WHERE replaced_size IS NOT NULL AND color_label IS NOT NULL;

-- The item stands for its labeled photo again, which isn't there anymore.
-- Its pixel size, duration and codec aren't known.
UPDATE media_items SET
    file_size = replaced_size,
    modified_at = replaced_modified_at,
    quick_hash = replaced_hash,
    capture_date = CASE WHEN kind = 'unsupported' THEN NULL ELSE replaced_capture_date END,
    width = NULL, height = NULL, orientation = NULL, duration_ms = NULL, codec = NULL,
    other_name = NULL, is_missing = 1
WHERE id IN (SELECT id FROM temp.replaced);

-- The photo that is there now is a new item, without the label.
INSERT INTO media_items (
    folder_id, kind, display_name, canonical_name, other_name,
    capture_date, width, height, orientation, duration_ms, codec,
    file_size, modified_at, date_added, quick_hash, is_provisional
)
SELECT
    folder_id, kind, display_name, canonical_name, other_name,
    capture_date, width, height, orientation, duration_ms, codec,
    file_size, modified_at, date_added, quick_hash, file_size > 0
FROM temp.replaced WHERE is_missing = 0 ORDER BY id;

DROP TABLE temp.replaced;

-- The last column holds the check on all four, so it goes first.
ALTER TABLE media_items DROP COLUMN replaced_capture_date;
ALTER TABLE media_items DROP COLUMN replaced_modified_at;
ALTER TABLE media_items DROP COLUMN replaced_hash;
ALTER TABLE media_items DROP COLUMN replaced_size;
```

Tried on the recorded catalog 4 with SQLite 3.55, filled with labels, items that remember a photo (a photo, a video, an unreadable and an empty file, and a missing one), missing and provisional items, a missing folder and an unfinished job. Every label stayed on its item, each remembered photo and its replacement became two items, and all other rows were unchanged. `integrity_check` and `foreign_key_check` found nothing. With 3.5 million items, 1,750 of which remembered a photo, it took 7 seconds. In the model described in decision 0021, the label followed the earlier photo after the migration, wherever that was found.
