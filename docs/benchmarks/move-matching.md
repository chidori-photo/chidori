# Matching moved files

Measured on 2026-12-24 at `97d7fe33` on an Apple M5 Pro with macOS 27.4, in a release build. `just bench-move-matching` makes catalogs with 350,000 and 3,500,000 photos in a temporary folder, and removes them afterwards. All photos are provisional and 50,000 have a fingerprint, as after a first index ([decision 0017](../decisions/0017-folder-states-and-missing-files.md#4-recognizing-moved-and-renamed-files), [#455](https://github.com/chidori-photo/chidori/issues/455)). One in seven has the same size, so that one step after the other goes through a very long list, and 1,000 were moved.

It needs all three build slots and a Mac that does nothing else, so indexing must not run.

All goals are met:

| | Goal | 350,000 photos | 3,500,000 photos |
|---|---:|---:|---:|
| Longest step of the indexer without a pause | 100 ms | 46 ms | 48 ms |
| Checking a folder that is opened meanwhile, longest | 200 ms | 3.7 ms | 3.3 ms |
| Most memory | The same for both | 11.5 MB | 13.0 MB |
| Comparing all | – | 16.1 s | 25.1 s |
| Comparing again, with nothing new | – | 0.9 s | 8.3 s |

- **Comparing again** reads the photos with a fingerprint once more. It runs in the background and gives way to a folder that is opened.
- **Not measured:** lookups on the NAS.

## Sizes that have to wait

Measured on 2026-12-29 on the same Mac while other builds ran, so the times are rough. `just bench-blocked-sizes` makes a catalog in which each file size has one new photo with a fingerprint and two unread ones, as in a library that got its first index not long ago. Nothing about them can be decided, but every check begins with going through them ([decision 0017](../decisions/0017-folder-states-and-missing-files.md#waiting-sizes), [#1166](https://github.com/chidori-photo/chidori/issues/1166)).

| 300,000 sizes, 900,000 photos | Before | After |
|---|---:|---:|
| A round of matching | 43 to 53 s | 6.4 to 7.8 s |
| Longest step | 4.1 ms | 6.8 ms |

- **Changed since:** "After" was measured when a step went through 200 sizes. Now it ends after 200 photos, here 67 sizes, so there are more and shorter steps. That wasn't measured.
- **Not measured:** a real catalog. There, a round over 358,000 such sizes had taken 341 s before.

## Searching for twins

Measured on 2026-12-25 on the same Mac, by the same command. Each scheduled rescan looks for labeled photos that share their size and modification time with another one ([decision 0017](../decisions/0017-folder-states-and-missing-files.md#twins), [#513](https://github.com/chidori-photo/chidori/issues/513)). Every 50th photo has a label, every tenth of those has a twin, and 1,000 of them are missing. One photo in seven has the same size.

| | 350,000 photos | 3,500,000 photos |
|---|---:|---:|
| Labeled photos | 7,000 | 69,820 |
| To read again | 699 | 6,982 |
| Search | 0.1 s | 2.7 s |
| Longest step | 19 ms | 67 ms |

- **A step looks for the twins of 2,000 photos.** With 200, the larger library took 20.5 s, and the longest step 64 ms. Each step goes once through all photos of the sizes in it, and nearly every step has a photo of the size that 500,000 share.
- **Matching still meets its goals:** its longest step was 49 ms, and an opened folder was checked after 3.6 ms at most.
- **Not measured:** reading the photos again, which depends on the NAS.

## Finding photos without a fingerprint

Measured on 2026-12-26 on the same Mac, by the same command. Between checks, chidori reads the photos that have no fingerprint yet ([decision 0017](../decisions/0017-folder-states-and-missing-files.md#two-kinds-of-checks), [#633](https://github.com/chidori-photo/chidori/issues/633)). First come those with the size of a missing photo, or of a new one that waits to be compared. The catalog has one connection, so the longest step is also how long somebody waits who wants to write. The goal is 100 ms, as above.

| | 350,000 photos | 3,500,000 photos |
|---|---:|---:|
| Nearly all without one: finding those that come first | 0.1 s | 0.5 s |
| Longest step | 12 ms | 63 ms |
| Finding all others | 0.1 s | 1.2 s |
| Longest step | 1.2 ms | 16 ms |
| All with one: finding out that nothing is left | 0.1 s | 1.1 s |
| Longest step | 1.2 ms | 16 ms |

- **The longest step** goes through the 500,000 photos that share one size.
- **Matching, opening a folder and the search for twins** took as long as before.
- **Not measured:** reading the photos, which depends on the NAS.

## Finding photos that can be copies

Measured on 2026-12-26 on the same Mac, but with a temporary test in a debug build while other builds ran, so a release build should be faster. `just bench-move-matching` times the same search since then, and hasn't been run for this table yet. Before all others, chidori reads the photos that share their size and dimensions with another one ([decision 0017](../decisions/0017-folder-states-and-missing-files.md#copies-first), [#547](https://github.com/chidori-photo/chidori/issues/547)). The goal is 100 ms for the longest step, as above.

3,500,000 photos of two dimensions, 50,000 of them with a fingerprint, in steps of 5,000:

| | One in seven has the same size | All have the same size |
|---|---:|---:|
| Share their size with another one | 750,001 | 3,500,000 |
| To read | 450,001 | 3,450,000 |
| Search | 3.5 s | 7.8 s |
| Longest step | 45 ms | 13 ms |

- **Steps of 2,000 or 10,000 photos** took 4.0 s and 3.1 s for the first library, and at most 41 ms and 35 ms each.
- **The search begins anew** in each check. After giving way, it goes on with the size it was in.
- **Not measured:** reading the photos, which depends on the NAS.

## Whether a folder can be moved

Measured on 2026-12-29 on the same Mac, by the same command. The details of the toolbar button ask this for the open folder, again and again while they are open ([decision 0017](../decisions/0017-folder-states-and-missing-files.md#safe-to-move), [#1055](https://github.com/chidori-photo/chidori/issues/1055)). All photos have a fingerprint, about every fourth has a label, and one in seven has the same size.

| | 350,000 photos | 3,500,000 photos |
|---|---:|---:|
| Labeled photos in the library | 90,300 | 908,680 |
| The root folder | 0.2 s | 2.7 to 2.8 s |
| One folder, with 46 or 466 labeled photos | 0.05 s | 0.5 s |
| Most memory of the process | 24 MB | 26 MB |

- **One folder takes that long** because one of its photos has the size that 500,000 share, so all of these have to be compared.
- **It holds up nobody:** it is one read off the main thread, and others read and write meanwhile. After it comes a break of ten times its length.
- **Not measured:** the app while it counts, and a catalog that macOS has to read from the disk first.
- **With smart collections and an index job:** measured later that day in another made-up library, with 48,000 folders and 875,000 labeled photos of 3,500,000. The root folder took 1.5 to 1.6 s, with 60 smart collections 1.6 s, and with an index job as well 1.8 to 1.9 s.
