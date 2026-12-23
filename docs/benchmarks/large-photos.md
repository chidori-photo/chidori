# Large photo benchmark record

How long the photos for Loupe view take, and whether to read a file in one go or let ImageIO read it (#207). Measured on 2026-12-23 on the maintainer's Mac, with synthetic photos on its own disk. **Nothing was read from the NAS.** The harness is `Benchmarks/LargePhotoBench`.

## Harness

Command: `just bench-large-photos`. It makes photos with 12 and 48 megapixels in Display P3 and measures the production adapter in a release build. "Fit" is as large as fits on the display of a 16-inch MacBook Pro (3456 x 2234 pixels).

macOS counts how often a process had to wait for a page of a file (page-ins). That shows in how many pieces ImageIO reads a file that it gets by path and that isn't in the Mac's memory. The delay is simulated: 7 ms for each read, which is one round trip to the NAS ([index-reads.md](index-reads.md)). It leaves out the time for sending the bytes, which is the same for both ways.

## Decoding

Median of seven runs, with the slowest in parentheses. It includes the conversion to Display P3.

| Photo | File | Fit | Every pixel | Memory for fit / every pixel |
|---|---:|---:|---:|---:|
| 12 megapixels, JPEG | 4.0 MB | 67 ms (91) | 37 ms (40) | 27 / 49 MB |
| 12 megapixels, HEIC | 3.6 MB | 60 ms (103) | 67 ms (88) | 27 / 49 MB |
| 48 megapixels, JPEG | 16.1 MB | 98 ms (99) | 151 ms (156) | 27 / 195 MB |
| 48 megapixels, HEIC | 14.3 MB | 78 ms (137) | 145 ms (198) | 27 / 195 MB |

ImageIO makes a 12-megapixel JPEG smaller more slowly than it decodes all of it. That wasn't worth a second way of decoding.

## Reading

Time to read and decode for "fit", with 7 ms per read:

| Photo | In one go, 4 MB per read | By path, page by page |
|---|---:|---:|
| 12 megapixels, JPEG | 78 ms | 2,479 ms (245 pieces) |
| 12 megapixels, HEIC | 62 ms | 2,260 ms (219 pieces) |
| 48 megapixels, JPEG | 140 ms | 9,782 ms (979 pieces) |
| 48 megapixels, HEIC | 120 ms | 8,531 ms (871 pieces) |

ImageIO maps the file and gets it in pieces of 16 KB, one memory page each. The numbers for "by path" are the worst case: macOS may read ahead or fetch several pages at once from a NAS, which wasn't measured. The decoder needed every page of the file, so reading only parts of it saves nothing.

## Conclusions

- Read the whole file first, in parts of 4 MB. Two other reasons weigh as much as the time: between two parts a read can be canceled, and a disconnect is an error. With a mapped file it would be a signal that ends the app.
- On the real NAS, sending the file will take most of the time. That is why the neighbors are loaded ahead.
- Thumbnails and indexing still give ImageIO a path. This record says nothing about whether they should change.
