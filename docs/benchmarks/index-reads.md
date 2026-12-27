# Index read benchmark record

Where indexing spends its time, and which way of reading photo metadata is fastest (#130). Measured on 2026-12-21 between 21:15 and 22:05 on the maintainer's Mac and NAS, over Wi-Fi as in normal use. The library was only read. The harness is `Benchmarks/IndexReadBench`.

## Harness

Command: `just bench-index-read`. It uses synthetic photos unless `CHIDORI_INDEX_FOLDERS` names a file with one `photo count<TAB>absolute folder path` per line.

- It uses the production folder listing, metadata reader and catalog writes, with a temporary catalog and made-up names. Since #106 all reads go through the indexer's `NASReader`; the results below are from before.
- No photo is read by two settings, because a second read is much faster. Folders are picked at random, with large folders (2,000 photos or more) in the same proportion as in the library, and their photos are split between the settings.
- The settings run in several rounds in a changing order.
- It prints only totals and timings, never a path or name, and stops after three folders that can't be listed or 25 unreadable photos in a row.

## Results

Main run: 468 folders, 4 rounds, no unreadable photos.

| Setting | Photos | Photos per second | Slowest to fastest round | One read, median / 95% | Readers busy |
|---|---:|---:|---:|---:|---:|
| Groups of 8 (before #130) | 10,217 | 33.3 | 30.5 to 40.8 | 170 / 327 ms | 77% |
| 8 at once | 10,282 | 47.3 | 33.3 to 55.1 | 129 / 312 ms | 95% |
| 16 at once | 10,219 | 56.5 | 53.0 to 58.3 | 213 / 473 ms | 87% |
| 8 at once, first 128 KB in one read | 10,288 | 53.4 | 48.3 to 56.8 | 130 / 229 ms | 94% |

Three smaller runs on other folders, with 1,200 to 2,000 photos per setting, gave the same order for the first three settings: 38 to 41, 58 to 65 and 67 to 75 photos per second. The single 128 KB read was slower than 8 at once in all three (53 to 59), and took five to six times as much network traffic.

## Where the time goes

Estimate for all 3.48 million photos in 38,741 folders:

| Part | Groups of 8 | 8 at once | 16 at once |
|---|---:|---:|---:|
| Listing folders | 4.7 h | 4.7 h | 4.7 h |
| Reading metadata | 29.0 h | 20.4 h | 17.1 h |
| Writing the catalog | 0.2 h | 0.2 h | 0.2 h |
| Total | 33.9 h | 25.3 h | 22.0 h |

The NAS was slower during the main run than in the smaller ones, and than in the earlier long run (35 items per second including listing, about 27 hours). The differences between settings are more reliable than the totals: 16 at once takes about 35% less time than groups of 8. At the speed of the smaller runs it would be about 18 hours.

- **Waiting for the slowest of each 8** leaves readers idle 23% of the time.
- **The disk isn't the main limit.** It was busy 33% of the time with groups of 8 and 53% with 16 at once, and needed about one disk read per photo. Loading photos into the NAS's memory first made chidori only about 5 to 10% faster.
- **The connection is.** Run directly on the NAS, 8 to 16 reads at once reached 155 to 192 photos per second, with the disk 100% busy. From the Mac, a photo read alone takes about 41 ms, against 8 ms on the NAS.
- **Each round trip takes about 7 ms,** almost all of it Wi-Fi: the router alone answers in 6 to 7 ms, and the NAS, which is wired, reaches the router in 0.2 ms. Opening a photo takes two round trips or more, and asking for its size, reading it and closing it take at least one each.
- **More than 16 at once** wasn't tested with chidori's own reader. A simple 64 KB read got 90 to 99 photos per second with 32 at once against 62 to 73 with 16, but one read then took about 300 ms. Reading from many folders at once instead of one after another didn't help.

Not explained: the first read of a photo is slower than its round trips account for, even when the NAS has it in memory. Reading it again is two to three times faster.

## NAS settings

The file-sharing settings were checked, not changed. Encryption is off, and the Mac extensions and several connections at once are on. Opportunistic locks are off, which stops the Mac from caching files. That is right for a library that is also changed directly on the NAS, and wouldn't help indexing, which opens each photo once.

## Conclusions

- Index with 16 reads always in progress, instead of groups of 8 (built in #106). Thumbnails need a separate limit (#135), because each single read gets slower, and indexing makes way for those in view ([#901](waiting-thumbnails.md)).
- The threads of `NASReader` cost about 0.1 ms per photo, measured with synthetic photos on the Mac's own disk on 2026-12-22. That doesn't matter next to 41 ms or more per read from the NAS.
- Keep letting ImageIO decide what to read.
- Speed up the network rather than the code if the full run has to be shorter still. A network cable should cut most of the 7 ms per round trip, but wasn't measured.
