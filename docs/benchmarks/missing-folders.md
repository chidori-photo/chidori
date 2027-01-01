# Labels while a large folder goes missing or gets another name

How long a label waits while chidori marks a folder that is gone from the NAS as missing, with everything inside it ([#903](https://github.com/nledford/chidori/issues/903), [decision 0017](../decisions/0017-folder-states-and-missing-files.md#missing-in-steps)). Measured on 2026-12-31 with `just bench-missing-folders`: release build, 58,000 made-up folders and 850,000 photos in a temporary folder, most of them in [the shape of a real library](../../Tests/LibraryShape/LibraryShape.swift). Apple M5 Pro, macOS 27.4, one run before and one after the change, right after each other. No builds or tests ran meanwhile, but the Mac wasn't otherwise idle.

A thread changes the label of one photo again and again meanwhile. The goal is less than 100 ms for the longest of these changes, in five runs of each.

| The folder has | Longest wait before | Longest wait after | Takes before (median) | Takes after |
|---|---:|---:|---:|---:|
| 270,000 photos | 633 ms | 45 ms | 0.6 s | 2.3 s |
| 8,575 folders inside each other, with 85,760 photos | 1,061 ms | 45 ms | 0.9 s | 2.4 s |
| 10,000 folders right in it, with 100,010 photos | 784 ms | 29 ms | 0.7 s | 1.2 s |

- **It takes longer as a whole,** because each step is saved on its own. That is in the background, and folders that the user opens go in between.
- **The step of 500 photos and folders isn't what takes the time:** in an earlier run with 250, the longest wait was 43 ms, and it took about as long.
- **Not measured:** the lookups on the NAS before, and a catalog that macOS has to read from the disk first.

## A folder gets another name

How long a label waits while the catalog gives a folder that was renamed outside chidori its new name, with everything inside it ([#643](https://github.com/chidori-photo/chidori/issues/643)). That is one transaction, which first looks at every labeled photo in the folder. Measured on 2026-12-31 with the same command, library and Mac, right after the folders that go missing. Each was renamed 20 times, to a longer name and back, and the catalog was opened again before each.

| The folder has | Labeled photos | Takes (median) | Longest | A label waits (median) | Longest |
|---|---:|---:|---:|---:|---:|
| 50,000 photos | 12,000 | 13 ms | 15 ms | 8 ms | 9 ms |
| 50,000 photos, all labeled | 50,000 | 51 ms | 57 ms | 25 ms | 30 ms |
| 10,000 folders right in it, with 100,010 photos | 24,000 | 58 ms | 63 ms | 48 ms | 54 ms |

- **The goal of less than 100 ms is met,** so a folder with up to 10,000 folders inside can get its new name this way.
- **A label waits for less than the whole time,** because the fingerprints that were read are prepared before the transaction begins.
- **Not measured:** a catalog that macOS has to read from the disk first, and the look for a NUL character in each path, which came after this run.
