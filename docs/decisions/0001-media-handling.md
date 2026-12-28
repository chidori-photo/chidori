# 0001: Media handling for the MVP

- **Status:** Accepted — 2026-12-20. Amended 2026-12-27: TIFF files are photos ([#969](https://github.com/chidori-photo/chidori/issues/969)).
- **Date:** 2026-12-20
- **Decides:** the "Media handling" open decision due before M0 in [docs/ROADMAP.md](../ROADMAP.md).

## Context

Before designing the M1 schema or running the M0 thumbnail benchmark, the MVP needs to know which files count as photos, whether RAW+JPEG pairs or Live Photos are grouped, whether videos are in scope, and how unsupported files appear.

A sampled, read-only inventory of the candidate NAS root was taken to answer this. Detailed counts, sizes, paths and file names are intentionally kept out of the repository; this record keeps only what the decision needs.

## Evidence (summary)

- The sampled library is overwhelmingly JPEG, with a small share of PNG, GIF, WebP and PSD stills, and a meaningful share of MKV videos.
- Not observed in the sample: RAW formats, HEIC/HEIF, AVIF, MP4, MOV, WebM, TIFF, BMP, RAW+JPEG pairs, or Live Photos. Absence in a sample is not proof they are absent from the full library.
- Extension case varies (upper-case `.JPG`/`.PNG` occur), so extension matching must be case-insensitive.
- File names include non-ASCII text and some NFD-normalized names; NFC normalization and canonical comparison keys are required.
- No case-insensitive or normalization collisions appeared in the sampled directories, but the rules must still handle them explicitly.
- OS metadata appears as `.DS_Store` files in some directories; no AppleDouble `._*`, `@eaDir`, `#recycle` or `lost+found` entries appeared in the sample. Ignore rules still cover those names.
- No symlinks or other non-regular entries were found in the sample.
- Full per-file metadata over SMB is slow enough that a complete inventory walk would take hours; details are in the M0 benchmark record.

## Decision

1. **MVP still photos:** JPEG (`.jpg`, `.jpeg`, `.jpe`, `.jfif`) as the primary format, with PNG, GIF, WebP, PSD and HEIC/HEIF treated as still images where ImageIO can produce a preview. Match extensions case-insensitively. A PSD that ImageIO cannot preview falls back to an unsupported tile. (Amended 2026-12-27: [TIFF](#tiff) too.)
2. **Videos:** supported as first-class library items alongside photos. Recognize the observed MKV plus common video containers (MP4, M4V, MOV, WebM). Videos get a grid thumbnail and can be labeled, rated and keyworded like photos. Playback opens in an external application such as IINA; the MVP has no built-in video player or editor.
3. **Unsupported files:** every regular non-junk file that is not a supported still or video is indexed and shown as a generic unsupported tile (name and type, no thumbnail) rather than hidden. This includes RAW formats, also those built like a TIFF (DNG, NEF, CR2), because the ending decides, and any unrecognized container.
4. **RAW, RAW+JPEG pairs and Live Photos:** no RAW parsing, RAW+JPEG pair logic or Live Photo grouping in the MVP. None were observed; a RAW file appears as an unsupported tile. A HEIC/HEIF still and a neighbouring MOV are indexed as separate items.
5. **OS/NAS junk:** never index `@eaDir`, `#recycle`, `Thumbs.db`, `lost+found` or anything whose name starts with a dot, such as `.DS_Store`, `._*` or `.dtrash`. (Amended 2026-12-22: all hidden names, because hidden trash folders hold deleted photos.)
6. **Indexing scope:** index only regular files; skip symlinks and other non-regular entries.

## TIFF

Decided by the maintainer on 2026-12-27 ([#969](https://github.com/chidori-photo/chidori/issues/969)): `.tif` and `.tiff` are photos, read with ImageIO like PSD. Some of the maintainer's have keywords in LightCraft, and an unsupported file can't get any.

- **Files that are already in the catalog as unsupported** become photos at the next check for changes, or with Reindex Folder. Nothing was added for that: each check reads once more what is stored as unsupported although its ending counts as a photo or video, because reading it may only have failed for a while ([#105](https://github.com/chidori-photo/chidori/issues/105)). So this also works for the next format, without a migration. Everything else about the item stays, and once it is a photo, it isn't read again. A damaged TIFF is read once in each check, like any damaged photo, and nothing is saved then.
- **The first page** is the photo.
- **Limits:** the same as for other photos in Loupe view, which are 256 MB and 150 million pixels. A TIFF with more pixels than that gets no thumbnail either, because the size is only a number in the file: one of 148 bytes that claimed 10 billion pixels took 3.5 GB of memory.
- **A file without a size is no photo.** ImageIO reports no size for a TIFF without a picture, or with less data than an uncompressed picture of its size needs.
- **Cut-off files** are recognized if the description of the picture comes after it, where ImageIO and many programs write it. If it comes first, the missing part is black, and nothing says so.

## Video metadata and poster-frame backend

Resolved by [decision 0002](0002-video-metadata-backend.md): use `ffprobe` for technical metadata and `ffmpeg` for poster frames behind the `ChidoriImaging` video adapter. Playback opens in an external player such as IINA.

## SMB observations relevant to M0

These came from the inventory attempts and should be counted as early M0 benchmark data:

- **Share:** an SMB 3.1.1 file share.
- **Directory listing (cold, serial):** about **305 files/s** and ~5 directories/s over 23 minutes; 7,107 directories and 425,715 files processed before stopping. Projecting 3.5M files at that rate gives roughly **3.2 hours** for a full listing-only walk, before reading any EXIF or thumbnails.
- **Per-file `stat`:** about **47 files/s** (28 seconds for 1,316 files). Full per-file metadata over SMB is not viable as a single-threaded pass.
- **Parallelism:** 16 concurrent directory readers degraded to ~59 files/s and stalled on early directories. That was code which has been replaced since. Several listings at once are faster ([m0.md](../benchmarks/m0.md#directory-walk-and-stat-throughput-preliminary-sampling-decision-0001)).
- **Volume identity:** `diskutil info` does not see the network volume. The approved remount test showed `f_fsid` and `URLResourceValues.volumeIdentifierKey` change on every mount, while the SMB server + share name stay stable; see [decision 0013](0013-volume-identity-on-smb.md) and [docs/benchmarks/m0.md](../benchmarks/m0.md).
- **Implication for M1:** indexing design must be benchmarked against these numbers before committing to the roadmap's 3–5 week M1 estimate. A single-threaded full index plus EXIF reads will be much slower than the schedule assumes.

## Consequences

- No RAW or Live Photo parsing code is needed for the MVP.
- The grid shows JPEG/PNG/GIF/WebP/PSD/TIFF/HEIC/HEIF stills, video items with thumbnails, and generic unsupported tiles for everything else non-junk.
- Videos are opened in an external player (for example IINA); there is no built-in playback or editing.
- Video thumbnail/metadata support for MKV adds a third-party decoder dependency decision (ffmpeg/ffprobe or another option) and a small scope increase to M0/M1/M2/M3.
- Extension checks are case-insensitive; path handling normalizes to NFC.
- M1's schema needs a media kind (photo, video, unsupported) on each indexed item, with no pair table.
