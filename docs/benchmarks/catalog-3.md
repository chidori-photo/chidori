# Upgrade to catalog 3

Measured once on 2026-12-22 for the migration `v3_no_random_keys` ([decision 0019](../decisions/0019-shuffle-strategies.md#7-no-stored-random-keys)): debug build, a made-up catalog 2 with 1,000,000 photos in 1,000 folders, in a temporary folder on the Mac's SSD. The catalog had just been written, so most of it was in memory, and the Mac was busy with other work.

| | |
|---|---:|
| Opening the catalog with the upgrade | 0.98 s |
| Catalog before | 412.1 MB |
| Catalog after | 412.1 MB, 40.8 MB of it free for new rows |
| Write-ahead log, needed on top | 152.0 MB |
| Catalog if it were compacted with `VACUUM` | 337.5 MB |

- The file doesn't shrink. The free part is used up before the catalog grows again, so compacting it isn't worth another step that can fail.
- The log keeps its size after the upgrade, because SQLite uses the file again. It grows with the catalog: expect about 0.5 GB for 3,500,000 photos.

## Picking a file for the connection check

The same catalog after the upgrade, 50 picks each, leaving out two folders and the files directly in a third.

| Catalog | Median | Longest |
|---|---:|---:|
| 0.5 % missing | 0.3 ms | 1.1 ms |
| 900,000 missing in a row | 0.3 ms | 0.6 ms |
| A gap of 9,000,000 IDs | 0.3 ms | 0.6 ms |
| Only the last 1,000 photos not missing | 1.7 ms | 65 ms |
| All missing, so nothing to find | 70 ms | 96 ms |

Only the last two rows read the photos one after the other, at most each one once.
