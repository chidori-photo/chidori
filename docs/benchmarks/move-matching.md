# Matching moved files

**Not measured yet.** `just bench-move-matching` makes catalogs with 350,000 and 3,500,000 photos in a temporary folder, and removes them afterwards. All photos are provisional and 50,000 have a fingerprint, as after a first index ([decision 0017](../decisions/0017-folder-states-and-missing-files.md#4-recognizing-moved-and-renamed-files), [#455](https://github.com/chidori-photo/chidori/issues/455)). One in seven has the same size, so that one step after the other goes through a very long list, and 1,000 were moved.

It needs all three build slots and a Mac that does nothing else, so indexing must not run.

| Goal | |
|---|---:|
| Longest step of the indexer without a pause | 100 ms |
| Checking a folder that is opened meanwhile | 200 ms |
| Memory | The same for both catalogs |
