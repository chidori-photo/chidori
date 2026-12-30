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

So a check reads 8 at once. At that rate, 830,000 labeled photos take about 5 to 6 hours instead of more than two days. Since then, chidori itself got only 8 to 28 a second, as measured [a day later](#the-priority-of-the-reads).

## Harness

Command: `just bench-fingerprints`. The production `CatalogIndexer`, catalog, `NASReader`, `UserWaits` and `ThumbnailService` read from a made-up NAS. A fingerprint takes 90 ms alone: 22 ms on the connection, which serves one read after the other, and 68 ms for round trips. So no more than 45 a second are possible. Everything else, such as the details of a photo or a thumbnail, takes 13.3 and 26.7 ms, as in [waiting-thumbnails.md](waiting-thumbnails.md). A thumbnail then takes 50 ms to decode.

The reads had the priority `.utility` then; the harness has the usual one since, like the app. "Before" is `f213b6d7`, "now" the change. Both programs ran one after the other. The first three rows are medians of three rounds, the fourth of 21.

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

The first version of the harness slept with `Thread.sleep` and measured 5.6 a second for one after the other. macOS puts off the timers of threads with the quality of service `.utility`, which the reads of checks and index jobs had then: 90 ms took 190 to 210 ms there, and 94 ms with `.userInitiated`. A strict timer now wakes them. The [older numbers for index reads](waiting-thumbnails.md) come from the version that slept.

It slows down reads from the network too, as the next section shows.

## The priority of the reads

Measured on 2026-12-28 between 8:30 and 9:00 PM on the real NAS, while nothing was built or tested until 8:47 PM. Read-only, 8 at once, each number from 9 to 20 seconds. The files were labeled photos in the order of their folders.

| Who read | Beside chidori | Fingerprints a second |
|---|---|---:|
| chidori 0.1.42, `.utility`, right after it was opened | | 28 |
| The same from 10 minutes later on | | 10 to 11 |
| A Python script, normal priority | yes | 34 and 38 |
| The same with `taskpolicy -c utility` | yes | 9 and 9 |
| A Swift program with threads of `.default` or `.userInitiated` | yes | 35 to 40 |
| The same with threads of `.utility` | yes | 21 to 25 |

- **The NAS wasn't the limit:** another 8 reads beside chidori's got 34 to 40 a second, and chidori stayed as fast as before.
- **A low priority was:** with it, opening and closing a file took about 190 and 170 ms instead of 20 and 7. In chidori, 8 threads were always busy, and 92 percent of their time went into opening, closing and asking for the size, 5 percent into reading.
- **16 at once were no faster than 8:** 15 and 15 a second instead of 20 and 15 in files spread over the library, 39 and 38 instead of 47 and 59 in single folders.
- **Listing a folder,** as when the user expands one in the tree, didn't take longer: a median of 252 ms beside 8 or 16 such reads, and 186 and 247 ms without. The slowest of 40 took 0.5 s beside 8, 1.8 s beside 16 and 0.5 to 0.9 s without.
- **Files of one folder are faster than spread ones:** opening takes 15 ms instead of 75 to 140.
- **Why macOS does that, as far as known:** it puts reads of low priority to sleep while others use the same volume, network volumes included (`man setiopolicy_np`). That is an inference: nobody has looked at a thread that sleeps there.
- **Open:** why chidori slowed down only some minutes after it was opened. It may have come to other folders.

So the reads of index jobs and checks have the usual priority now. They make way for what the user waits for as before (`UserWaits`), one read at a time. The numbers for chidori with it follow after the next release.

## A backup beside other reads

Measured on 2026-12-28 on the real NAS, while the Mac was also running tests: 24 parts of 8 MiB, read as a backup reads them back ([#1110](https://github.com/chidori-photo/chidori/issues/1110)).

| Priority of the threads | Beside 8 reads of the usual priority | Alone |
|---|---:|---:|
| `.utility` | 5 and 62 MB/s | 50 to 97 MB/s |
| The usual one | 46 and 87 MB/s | 50 to 97 MB/s |

The numbers vary a lot. Since December 29, 2026, backups have the usual priority and make way for what the user waits for, one of 8 parts for two seconds at most ([decision 0016](../decisions/0016-nas-connection-checks.md)). For 170 parts sent and read back, that is at most 88 seconds. This is counted, and a test holds it, but nobody has measured it on the NAS.

**Open, to be measured on the real NAS before and after that change:**

- A whole backup beside a check for changes: how long sending and reading back take.
- Whether a low priority slowed down writing and `fsync` too. Only reading was measured.
- A whole backup while the user scrolls all the time, and how much later the thumbnails come while up to 8 parts follow each other.

## Past the Mac's memory

Since [#1246](https://github.com/chidori-photo/chidori/issues/1246), chidori reads photos with `F_NOCACHE` ([why](folder-times.md#what-the-mac-remembers)). Command: `just measure-original-reads <folder> 256 photo.jpg`. Measured on 2026-12-30 with a made-up JPEG of 4.3 MB on the Mac's own disk, 16 at once, three runs before and three after, in turns. "Just read" means that another program's kind of read, `Data(contentsOf:)`, had read the whole file right before. A fingerprint includes looking up the file.

| Way | One read before, median | after | A second before | after |
|---|---:|---:|---:|---:|
| fingerprint | 0.4 ms | 0.4 ms | 6,411 to 8,839 | 6,944 to 11,651 |
| fingerprint, just read | 0.2 ms | 0.2 ms | 31,580 to 32,886 | 30,868 to 32,122 |
| details | 0.4 ms | 0.4 ms | 15,631 to 25,086 | 15,294 to 22,643 |
| thumbnail | 34.2 to 34.6 ms | 34.7 to 36.4 ms | 424 to 437 | 397 to 431 |
| large photo's file | 3.7 ms | 3.8 to 3.9 ms | 3,507 to 4,047 | 3,811 to 3,951 |
| large photo's file, just read | 0.9 to 1.0 ms | 0.9 to 1.0 ms | 11,724 to 12,257 | 11,674 to 12,031 |

- **On the Mac's own disk, it costs little:** in the median, fingerprints and details take as long as before, thumbnails 0 to 6% longer, and a large photo's file 3 to 5%. The numbers a second before and after overlap in every row.
- **"Just read" in this table says nothing about the NAS.** With such a first read, the Mac's own disk still answers from memory. The NAS is now asked again, for example for the thumbnail of a photo whose details were just read, or when Loupe view needs another size of the same photo.
- **The command has changed since:** for "just read", chidori itself now reads the file first, in the same way. Before the change, that left what it read in the Mac's memory, and the SMB client could put off closing the file. Now it does neither. "Details, then fingerprint" is new too: both reads of a new photo, one after the other, with a lookup in between that indexing does without. Neither is in the table.

**Open, to be measured on the real NAS before and after that change:** the same command with a folder there and 64 copies, which reads 8 at once like a check, and writes about 2.5 GB.

## Not measured

- **chidori on the real NAS** with the usual priority and thumbnails beside it, and index jobs, which read 16 at once.
- **How 8 at once compare with 4 or 16 in chidori's own code.** The number comes from the script.
