# Sorting by date modified

How long sorting by the file's modification date takes, and what its folder index costs ([decision 0024](../decisions/0024-date-modified-sort.md)). Measured on 2026-12-25 with Python's `sqlite3` on a temporary synthetic catalog on the Mac's own disk. No builds or tests ran meanwhile. The table had the columns a sort query needs (`id`, `folder_id`, `canonical_name`, `modified_at`, `capture_date`, `date_added`) and the existing folder indexes for filename, capture date and date added. It held 3,500,000 photos in about 50,000 folders, including one folder with 10,000 photos.

| Query on the 10,000-photo folder | Median of 10 | Query plan |
|---|---:|---|
| Before the index | 2.70 ms | Search `idx_media_items_folder_name`, then a temporary B-tree for order |
| With `idx_media_items_folder_modified_at` | 1.34 ms | Search the covering index, no temporary sort |

The review of the change measured again on the same day, also with synthetic data: main's full catalog 11 schema with 3,500,000 photos in 50,000 folders, again with Python's `sqlite3`. Times are medians.

| Query in the review, sorted by Date Modified | Without the index | With it |
|---|---:|---:|
| The 10,000-photo folder | 2.67 ms | 1.38 ms |
| One top folder with its subfolders (69,801 photos) | 103 ms | 31 ms |
| The root folder with all subfolders (3,500,000 photos) | 5,779 ms | 1,833 ms |

- Building the new index on all 3,500,000 rows took 4.4 s in the review, of which 0.84 s was processor time. The first measurement gave 0.8 s.
- It added 114 MB to this narrow table. The real `media_items` table is wider, but the index stores the same keys and row IDs, so its size is in the same range; for comparison the shuffle index was 106 MB for the full schema in [shuffle.md](shuffle.md).
- The margin on 10,000 photos is small in absolute time, but the covering index also avoids reading table rows and keeps Date Modified on the same path as the other stored sort orders. With subfolders the index matters most: sorting is about three times as fast. How that works was already decided in [decision 0022](../decisions/0022-photos-in-subfolders.md): SQLite sorts the population without another index over the whole library.
