# 0031: The catalog's schema stays

- **Status:** Accepted — 2026-12-30, by the maintainer.
- **Date:** 2026-12-30
- **Decides:** whether the catalog gets a fresh, smaller schema, with a one-off script that moves the data ([#1217](https://github.com/nledford/chidori/issues/1217)).

## Context

The catalog of about 3.5 million photos takes 1.2 GB. The maintainer was open to a new schema and a script. So the question was only what it gains, not whether moving is a nuisance.

## Decision

The schema stays. Changes go on as single migrations ([decision 0018](0018-versions-and-releases.md)).

## Why

Measured on 2026-12-30 at `e397c50c`, on a copy of the real catalog, while other builds ran on the Mac. The fresh schemas had only a few of the checks and no triggers, so real ones wouldn't be faster. Each row also has the changes of those above it.

| | Size | The whole library sorted by name |
|---|---:|---:|
| Today | 1,160 MB | 2.4 s |
| Today's schema, compacted | 1,035 MB | 1.1 s |
| Kinds and labels as numbers | 997 MB | 2.1 s |
| One index of names instead of two | 906 MB | 1.4 s |
| The compared name only where it differs from the name | 868 MB | 2.3 s |

- **Nobody would notice it.** The times differ by chance, not by schema: the first row took 1.3 s in another run.
- **The space comes back.** Most photos have no fingerprint yet, and each one makes its row longer.
- **The script would be the riskiest step there is** for labels, ratings and keywords. It also has to keep every ID: smart collections, random orders, thumbnails and the place at the next start use them.

## Alternatives not chosen

- **One index of names.** The two differ only in the few missing photos. But saving a photo writes as much with one as with two, and the unique one keeps two photos from having the same place (D4).
- **The compared name only where it differs.** If the name of a file changed only in case, chidori would take it for another photo, and the label would stay with the old one.
- **Tables for cameras, lenses or other EXIF texts.** The catalog doesn't store any.
- **`VACUUM`.** 11% smaller, but not for long.
- **A larger page cache.** It made no clear difference.

## When to look at it again

If the catalog has to store something for each photo that the table of photos has no room for, or if a query that the user waits for misses its goal because of the schema.
