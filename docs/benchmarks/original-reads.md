# Original read benchmark record

How chidori reads the details and thumbnails of photos without changing their status time on the NAS, and what that costs (#1004). Measured on 2026-12-27 on the maintainer's Mac, with made-up photos on its own disk, and the status time on 2026-12-28 on the NAS, once more on 2026-12-30 with opening without reading ([#1246](https://github.com/chidori-photo/chidori/issues/1246)). The harness is `Benchmarks/OriginalReads`.

## Why

ImageIO maps a file into memory when it gets its path. On the NAS, that sets the file's status time (`ctime`), and so does any read-only `mmap`. Listing, `cat` and `pread` don't. Backup programs that compare the status time then read the file again completely.

## How chidori reads now

ImageIO can't say which bytes it needs. With a data provider instead of a path, it asked for the whole file in each of 22 made-up files, also for the details. Giving it only the first 128 KB isn't enough either: the details came out different for some JPEG, GIF, WebP, PSD, TIFF and AVIF files, without an error.

So `PartlyReadPhoto` gives ImageIO memory as large as the file, with only the first 128 KB in it, and then asks macOS which other pages were used. It reads those and asks ImageIO again, until ImageIO saw nothing that wasn't read. The result is the one for the whole file, whatever the format. `SameAsByPathTests` compares 15 made-up photos in all formats that chidori reads, whole and cut off, with ImageIO by path. Once, 30 larger ones of up to 156 MB from ffmpeg, ImageMagick, `cwebp` and exiftool were compared too, and all details and thumbnails were the same.

- **Limits:** ImageIO opens no file of 2 GB or more, by its path either, and there is no smaller limit: the library has photos above 256 MB, and they keep their thumbnails. Two made-up ones of 300 MB, a TIFF and a PSD, got the same thumbnails as by path. A thumbnail that nobody waits for anymore stops before the next part of up to 4 MB. Reading details can't be canceled, as before: that is one read for nearly every photo.
- **Without a preview** a photo is needed completely for its thumbnail. Up to 64 MB it is read in one go. HEIC says whether it has a preview. For JPEG chidori has to try, which is the difference below: ImageIO decodes a photo of which only the start is there.

## Does the status time stay?

Command: `just check-status-time <folder> [command]`. It makes made-up files in a new folder inside the one named, opens them in each way that chidori knows, compares their status time before and after, and removes them again. Controls map files on purpose. It ends with 0 if chidori changed nothing and a control did, with 1 if chidori changed something, and with 3 if the folder can't show it, like any on the Mac's own disk.

The Mac that reads may remember an old time. So give it a command that prints the status time and path of each file as the NAS sees them, or a second connection. `RUN` in it becomes the name of the new folder:

```sh
just check-status-time /Volumes/share/scratch \
  "ssh server 'cd /path/of/scratch && find RUN -type f -exec stat -c \"%z %n\" {} +'"
just check-status-time /Volumes/share/scratch "stat -f '%Fc %N' /Volumes/share-1/scratch/RUN/*/*"
```

| Way of reading | Mac's own disk | NAS |
|---|---|---|
| Listing, lookup, connection check, fingerprint | same | same |
| Opening without reading (2026-12-30, 8 files on the NAS) | same | same |
| Details and thumbnail of a photo, large photo | same | same |
| Details and thumbnail of a video (ffprobe, ffmpeg) | same | same |
| Control: ImageIO by path, `mmap` | same, so it can't be seen there | changed, for each file |

## What it costs

Command: `just measure-original-reads <folder> [copies [photo]]`, with a name from the table for only that photo. 64 copies of each photo in each way, 16 at once, in 8 rounds with another way first in each. Since 2026-12-30 it also reads fingerprints and the files of large photos, not in this table ([results](fingerprint-reads.md#past-the-macs-memory)). No file is read twice, and the Mac doesn't keep them in memory. "From the disk" is what macOS counts for the process. On the NAS, the last column of the output counts what the Mac received instead.

| Photo | Size | Way | Photos per second | One read, median | From the disk |
|---|---:|---|---:|---:|---:|
| preview.jpg | 4.4 MB | details, by path | 14788 | 0.2 ms | 16.0 KB |
| preview.jpg | 4.4 MB | details, chidori | 16111 | 0.3 ms | 128 KB |
| preview.jpg | 4.4 MB | thumbnail, by path | 7472 | 0.6 ms | 16.0 KB |
| preview.jpg | 4.4 MB | thumbnail, chidori | 8131 | 0.8 ms | 128 KB |
| photo.jpg | 4.3 MB | details, by path | 4839 | 0.3 ms | 16.0 KB |
| photo.jpg | 4.3 MB | details, chidori | 12179 | 0.4 ms | 128 KB |
| photo.jpg | 4.3 MB | thumbnail, by path | 258 | 27.9 ms | 4244 KB |
| photo.jpg | 4.3 MB | thumbnail, chidori | 235 | 32.5 ms | 4244 KB |
| photo.heic | 3.8 MB | details, by path | 1002 | 3.3 ms | 128 KB |
| photo.heic | 3.8 MB | details, chidori | 2874 | 1.7 ms | 128 KB |
| photo.heic | 3.8 MB | thumbnail, by path | 37.2 | 202 ms | 3672 KB |
| photo.heic | 3.8 MB | thumbnail, chidori | 39.0 | 196 ms | 3672 KB |
| photo.png | 17.0 MB | details, by path | 2773 | 0.9 ms | 32.0 KB |
| photo.png | 17.0 MB | details, chidori | 3298 | 1.2 ms | 128 KB |
| photo.png | 17.0 MB | thumbnail, by path | 51.9 | 129 ms | 16640 KB |
| photo.png | 17.0 MB | thumbnail, chidori | 60.9 | 125 ms | 16640 KB |
| photo.tif | 36.6 MB | details, by path | 3344 | 0.4 ms | 28.0 KB |
| photo.tif | 36.6 MB | details, chidori | 2832 | 1.6 ms | 140 KB |
| photo.tif | 36.6 MB | thumbnail, by path | 78.4 | 50.6 ms | 35724 KB |
| photo.tif | 36.6 MB | thumbnail, chidori | 219 | 34.2 ms | 35724 KB |
| photo.psd | 36.8 MB | details, by path | 5600 | 0.3 ms | 16.0 KB |
| photo.psd | 36.8 MB | details, chidori | 4310 | 0.9 ms | 128 KB |
| photo.psd | 36.8 MB | thumbnail, by path | 70.9 | 53.3 ms | 35956 KB |
| photo.psd | 36.8 MB | thumbnail, chidori | 156 | 47.6 ms | 35956 KB |
| photo.gif | 4.5 MB | details, by path | 350 | 4.1 ms | 4444 KB |
| photo.gif | 4.5 MB | details, chidori | 605 | 7.1 ms | 4444 KB |
| photo.gif | 4.5 MB | thumbnail, by path | 65.7 | 102 ms | 4444 KB |
| photo.gif | 4.5 MB | thumbnail, chidori | 74.4 | 103 ms | 4444 KB |

All photos have 12 megapixels; `preview.jpg` has a small preview in its details, like most from cameras.

- **Details** take one read of 128 KB instead of 16 to 32 KB in several small ones. A GIF is needed completely either way, because ImageIO counts its pictures, and a TIFF needs its end too.
- **Thumbnails** of photos without a preview read the same amount. A JPEG takes about 5 ms longer, 9% fewer per second here, and nearly all of that is work of the processor, not of the disk. The other formats aren't slower.

- **A large PNG without a preview,** 121 MB, took 7 rounds and 0.58 s instead of 0.25 s by path. Such files are rare.

Not measured: a file from a real camera, and the speed on the NAS. There the 128 KB for the details are 4 to 8 times what ImageIO reads by path, but in one round trip instead of several.

