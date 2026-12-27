# Smart collections

How long it takes to find the photos of a smart collection ([decision 0023](../decisions/0023-smart-collections.md#6-finding-the-items)). Measured on 2026-12-24 with `just bench-smart-collections`: release build, the production catalog and query, 3,500,000 made-up photos in 3,900 folders, 2,000 keywords and about 5,800,000 links in a temporary folder, which is removed afterwards. Apple M5 Pro, macOS 27.4. No builds or tests ran meanwhile, but the Mac wasn't otherwise idle.

The goal was 2 seconds for each. All meet it, so no index is needed.

| 3,500,000 photos | Found | Median | Longest |
|---|---:|---:|---:|
| Label | 83,333 | 0.21 s | 0.22 s |
| No label | 3,333,334 | 0.38 s | 0.38 s |
| Capture date, one year | 171,814 | 0.22 s | 0.23 s |
| Folder with 100 subfolders | 90,698 | 0.18 s | 0.18 s |
| Keyword with few photos | 2,917 | 0.01 s | 0.01 s |
| Keyword with 1,000 nested ones | 1,166,666 | 0.73 s | 0.78 s |
| Not that keyword | 2,333,334 | 0.95 s | 1.01 s |
| No keyword | 2,333,334 | 0.72 s | 0.74 s |
| That keyword, one year and red, the keyword first | 4,007 | 0.66 s | 0.70 s |
| The same, the keyword last | 4,007 | 0.65 s | 0.66 s |
| Any of 10 keywords | 1,166,666 | 0.66 s | 0.67 s |
| Any of 100 keywords | 1,166,666 | 1.07 s | 1.11 s |
| In another collection, and one year | 53,264 | 0.64 s | 0.65 s |
| One year, but not in another collection | 118,550 | 0.59 s | 0.59 s |
| Two collections that share a third one | 3,425,000 | 1.47 s | 1.47 s |
| 3 shared collections in a row | 241,667 | 0.59 s | 0.59 s |
| 5 shared collections in a row | 241,667 | 0.89 s | 0.90 s |
| 10 shared collections in a row | 83,333 | 1.60 s | 1.61 s |

- **The order of the rules makes no difference** any more: with the slow rule first or last, it takes the same time.
- **10 shared collections in a row** take 1.6 seconds, and 5 take 0.9. So the limit of 10 layers (`CatalogDatabase.maxLayers`) stays.
- The benchmark needs all three build slots, and indexing must not run.

## Text in the path

Measured on 2026-12-24 at `97d7fe33`, after the rule for a text in the path ([#468](https://github.com/chidori-photo/chidori/issues/468)), in the same way. All meet the goal of 2 seconds.

| 3,500,000 photos | Found | Median | Longest |
|---|---:|---:|---:|
| Path contains a whole folder name | 898 | 0.14 s | 0.14 s |
| Path contains a part of folder names | 996,780 | 0.30 s | 0.31 s |
| Path contains a part of filenames | 1,111 | 0.26 s | 0.26 s |
| Path contains a folder name and the start of a filename | 898 | 0.19 s | 0.19 s |
| Path contains a text that no path has | 0 | 0.24 s | 0.24 s |
| Path doesn't contain that text | 3,500,000 | 0.39 s | 0.39 s |
| Path doesn't contain a part of filenames | 3,498,889 | 0.40 s | 0.40 s |
| Path contains any of 10 texts that no path has | 0 | 0.84 s | 0.86 s |
| In another collection, and a part of filenames in the path | 342 | 0.67 s | 0.68 s |
| A part of filenames in the path, but not in another collection | 769 | 0.66 s | 0.67 s |

The rules in the first table take as long as before. In one of three runs, 10 shared collections in a row took up to 2.1 seconds. In the other two it was 1.6 at most, so that was probably other work on the Mac.

## Number of keywords

Measured on 2026-12-27, after the rule for the number of keywords ([#968](https://github.com/chidori-photo/chidori/issues/968)), in the same way. Two thirds of the photos have no keyword, and all others have five.

| 3,500,000 photos | Found | Median | Longest |
|---|---:|---:|---:|
| No keyword, as before | 2,333,334 | 0.72 s | 0.73 s |
| Keyword with 1,000 nested ones, as before | 1,166,666 | 0.66 s | 0.67 s |
| Number of keywords is 5 | 1,166,666 | 0.78 s | 0.79 s |
| Number of keywords is not 5 | 2,333,334 | 0.83 s | 0.83 s |
| Number of keywords is at least 2 | 1,166,666 | 0.78 s | 0.79 s |
| Number of keywords is less than 2 | 2,333,334 | 0.83 s | 0.84 s |
| Number of keywords is less than 2, one year and red | 0 | 0.18 s | 0.19 s |
| Any of four rules: the number of keywords is 2, 3, 4 or 5 | 1,166,666 | 2.02 s | 2.02 s |

- **It takes about as long as other rules about keywords,** so there is no new index.
- **Each further one in an "any of" group adds about 0.4 seconds,** because SQLite counts again for each. Two or three stay below the goal of 2 seconds, and "is between" is one rule. So these aren't worked out together, unlike several keywords.

Opening such a collection, from the catalog to a finished order:

| 3,500,000 photos | Order | Found | Median | Longest |
|---|---|---:|---:|---:|
| Number of keywords is at least 2 | Filename | 1,166,666 | 1.04 s | 1.06 s |
| Number of keywords is at least 2 | Capture date | 1,166,666 | 1.22 s | 1.28 s |
| Number of keywords is at least 2 | Random | 1,166,666 | 0.92 s | 1.04 s |
| Number of keywords is at least 2 | Random, balanced by folder | 1,166,666 | 0.97 s | 1.05 s |
| Number of keywords is less than 2 | Filename | 2,333,334 | 1.34 s | 1.43 s |
| Number of keywords is less than 2 | Capture date | 2,333,334 | 1.68 s | 1.69 s |
| Number of keywords is less than 2 | Random | 2,333,334 | 1.07 s | 1.19 s |
| Number of keywords is less than 2 | Random, balanced by folder | 2,333,334 | 1.12 s | 1.12 s |

In the same run, the keyword with 1,000 nested ones took 0.92, 1.09, 0.81 and 0.85 seconds.

## Opening one

Measured on 2026-12-26 with `just bench-smart-collections`: the time from the catalog to a finished order, without the first page of photos. The median and the longest of 5. `CHIDORI_OPENING_ONLY=1` measures only this.

| 3,500,000 photos | Order | Found | Median | Longest |
|---|---|---:|---:|---:|
| Label | Filename | 83,333 | 0.18 s | 0.18 s |
| Label | Capture date | 83,333 | 0.19 s | 0.21 s |
| Label | Random | 83,333 | 0.18 s | 0.19 s |
| Label | Random, balanced by folder | 83,333 | 0.19 s | 0.19 s |
| Keyword with 1,000 nested ones | Filename | 1,166,666 | 0.89 s | 0.90 s |
| Keyword with 1,000 nested ones | Capture date | 1,166,666 | 1.06 s | 1.06 s |
| Keyword with 1,000 nested ones | Random | 1,166,666 | 0.78 s | 0.78 s |
| Keyword with 1,000 nested ones | Random, balanced by folder | 1,166,666 | 0.82 s | 0.83 s |
| No label | Filename | 3,333,334 | 0.81 s | 0.81 s |
| No label | Capture date | 3,333,334 | 1.31 s | 1.34 s |
| No label | Random | 3,333,334 | 0.38 s | 0.40 s |
| No label | Random, balanced by folder | 3,333,334 | 0.51 s | 0.52 s |

- **Sorting adds little,** because finding and sorting are one query. The design expected up to 3.5 seconds for a collection with nearly everything, and it is 1.3. With nothing cached, right after starting the Mac, it wasn't measured and takes longer.
- **Folders open as fast as before** (`just bench-shuffle-sessions` before and after, with 3,500,000 photos): sorted by filename 1.53 and 1.57 seconds, by capture date 1.77 and 1.78, random 0.44 both times.
