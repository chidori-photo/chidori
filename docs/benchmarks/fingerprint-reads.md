# Benchmark record: fingerprints, several at once

How many photos a check reads per second for their fingerprints, one after the other and 8 at once, and what that costs thumbnails in view ([#147](https://github.com/chidori-photo/chidori/issues/147)). Measured on 2026-12-27 on the maintainer's Mac, while other builds and tests ran. **The harness reads nothing from the NAS.** It is `Benchmarks/WaitingThumbnailsBench/FingerprintBench.swift`.

## On the real NAS

Measured that evening over Wi-Fi, before the change:

| Who read | At once | Fingerprints a second |
|---|---:|---:|
| chidori | 1 | 4.4 |
| A script with the same reads, two rounds, while chidori was reading too | 1 | 8 to 11 |
| | 4 | 25 to 31 |
| | **8** | **43** |
| | 16 | 33 to 52 |
| | 32 | 27 to 40 |

So a check reads 8 at once. At that rate, 830,000 labeled photos take about 5 to 6 hours instead of more than two days. chidori itself **hasn't been measured on the NAS since the change**.

## Harness

Command: `just bench-fingerprints`. The production `CatalogIndexer`, catalog, `NASReader`, `UserWaits` and `ThumbnailService` read from a made-up NAS. A fingerprint takes 90 ms alone: 22 ms on the connection, which serves one read after the other, and 68 ms for round trips. So no more than 45 a second are possible. Everything else, such as the details of a photo or a thumbnail, takes 13.3 and 26.7 ms, as in [waiting-thumbnails.md](waiting-thumbnails.md). A thumbnail then takes 50 ms to decode.

"Before" is `f213b6d7`, "now" the change. Both programs ran one after the other. The first three rows are medians of three rounds, the fourth of 21.

| | Before | Now |
|---|---:|---:|
| Labeled photos without a fingerprint, 400 in a folder | 11.0 a second | 44.2 a second |
| Labeled twins, 200 in a folder | 11.0 a second | 43.9 a second |
| New photos, 200 in a folder, details and fingerprint | 7.6 a second | 27.5 a second |
| A folder with 10,000 photos in which nothing changed, without any delay of the NAS | 148 ms (117 to 175) | 116 ms (113 to 129) |

The last row only shows that looking at unchanged files hasn't become slower. An earlier run had 115 and 114 ms.

## Thumbnails beside it

100 other photos come into view at once. The time is until the last one has its thumbnail.

| | Before | Now |
|---|---:|---:|
| Alone | 1.41 s | 1.42 s |
| The first window while a check reads, median of 7 (slowest) | 1.42 s (1.42) | 1.51 s (1.52) |
| 15 windows, one every 1.6 s, while a check reads, median (slowest) | 1.43 s (1.44) | 1.43 s (1.52) |
| Fingerprints a second meanwhile | 0.4 | 0.4 |

- **The first window takes 0.09 s longer,** because up to 8 reads are in progress when it is asked for, and nothing can end them. Beside an index job it is the same ([1.50 to 1.53 s](waiting-thumbnails.md#a-new-window)).
- **All that follow take as long as before.** While the user waits, a check reads one photo at a time, and each makes way for two seconds ([decision 0016](../decisions/0016-nas-connection-checks.md)).

## Sleeping in the background

The first version of the harness slept with `Thread.sleep` and measured 5.6 a second for one after the other. macOS puts off the timers of threads with the quality of service `.utility`, which the reads of checks and index jobs have: 90 ms took 190 to 210 ms there, and 94 ms with `.userInitiated`. A strict timer now wakes them. The [older numbers for index reads](waiting-thumbnails.md) come from the version that slept.

chidori read half as fast as the script on the real NAS, too. Whether `.utility` also slows down reads from the network wasn't measured.

## Not measured

- **chidori on the real NAS** since the change, and thumbnails beside it.
- **How 8 at once compare with 4 or 16 in chidori's own code.** The number comes from the script.
