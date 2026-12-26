# Ratings

Measured on 2026-12-25 for the migration `v13_ratings` ([decision 0025](../decisions/0025-ratings-and-rejected-photos.md)): made-up catalogs with 3,500,000 photos in 3,500 folders and 1,576 MB, on the Mac's SSD in a temporary folder. The Mac was busy with other work.

## The upgrade

| Step, with macOS's SQLite 3.54 | Time |
|---|---:|
| Add the column, whose check reads every row once | 10.2 s |
| Remove the index for shuffles | 0.03 s |
| Make it again with the rating | 1.1 s |
| Save | 0.9 s |

- **No row is written.** Adding the column alone put 8 KB into the write-ahead log. With the index it was 96 MB, and the catalog's file kept its size.
- **Opening the catalog in chidori** (debug build) took 14.5 and 17.1 s from catalog 12. From catalog 11, which release 0.1.16 has, it took 14.6 and 14.8 s, with the index of migration 12. This happens once.
- **Most of it is waiting for the SSD.** With the rows in memory already, adding the column took 3.0 s. Without the check it took 3.3 s, so leaving the check out would save nothing: SQLite reads a `STRICT` table for any new column that is `NOT NULL`.

## Looking for annotated photos

200 folders with 200,000 photos, 4,000 of them with a label, and no keywords. The query of `annotatedItemsWithFingerprintSQL`, run twice:

| Index for shuffles | Time |
|---|---:|
| Without the rating | 73 to 74 ms |
| With the rating | 21 to 24 ms |

Without it, SQLite reads the row of each photo without a label. The query plan is the same, so `lookingForAnnotatedPhotosDoesNotReadTheRowsOfTheOthers` looks at which columns SQLite reads from the rows.

## Rating 10,000 photos

In the same catalog, debug build, four runs each:

| | |
|---|---:|
| Reject them | 0.50 to 0.51 s |
| Undo that | 0.17 to 0.18 s |

`just bench-keywords` times both in a release build.
