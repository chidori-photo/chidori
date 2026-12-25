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
