# ImageIO, CoreGraphics and UniformTypeIdentifiers

`ThumbnailSpike` uses Apple's image pipeline directly:

```swift
let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary)
let options: [CFString: Any] = [
    kCGImageSourceCreateThumbnailFromImageIfAbsent: true, // reuse embedded thumbnail if present
    kCGImageSourceCreateThumbnailWithTransform: true,      // honor EXIF orientation
    kCGImageSourceThumbnailMaxPixelSize: 512,              // bounding box
    kCGImageSourceShouldCacheImmediately: true,
]
let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
```

- `CGImageSource` reads the container lazily; `CGImage` is the decoded bitmap; `CGImageDestination` writes one (here JPEG via `UTType.jpeg`) into `NSMutableData`.
- Those `CFString`/`CFDictionary` types are toll-free bridged to Foundation `String`/`NSDictionary`; `as CFDictionary` is a bridge cast, not a runtime conversion loop.
- `kCGImageSourceCreateThumbnailFromImageIfAbsent` lets ImageIO use an embedded preview instead of decoding the full image, which matters for RAW/HEIC/JPEG.
- All ImageIO work is blocking C-level work; in production it must run off the main actor inside `ChidoriImaging`.
- The `ThumbnailGenerator` port produces thumbnail JPEG bytes for photos and videos. `ChidoriImageDecoder` implements it: `ImageIOThumbnailGenerator` uses `kCGImageSourceCreateThumbnailFromImageIfAbsent`, `kCGImageSourceCreateThumbnailWithTransform` and `kCGImageSourceThumbnailMaxPixelSize` so embedded previews are reused, EXIF orientation is applied, small images are never upscaled, and output is encoded as baseline JPEG at the spec quality. `FFmpegVideoPosterGenerator` extracts one frame with `-frames:v 1`, bounds each scale axis with `min(max,iw)`/`min(max,ih)` so videos are not upscaled, writes JPEG to stdout (`image2pipe`), and maps process launch failure, timeout, cancellation and bounded-output overflow to typed errors. Unsupported media kinds fail with `ImageDecodingError.unsupported` without touching the file. The port blocks its thread, so only `ThumbnailService` calls it, through a `NASReader`. Canceling a `ReadCancellation` ends ffmpeg.
- ImageIO metadata uses `CGImageSourceCopyPropertiesAtIndex` with `kCGImageSourceShouldCache: false`; only pixel dimensions, orientation and EXIF `DateTimeOriginal` are read. EXIF dates are parsed strictly and stored as if the camera's clock showed UTC, because EXIF has no time zone.
- A video that recorded its time only in UTC is converted to local clock time with Foundation's `TimeZone.secondsFromGMT(for:)`, which gives the offset on that date, daylight saving time included. `secondsFromGMT()` without a date gives today's offset, which is wrong for half the year. The time zone is a parameter of `ChidoriImageDecoder` (default `.current`, the Mac's), so tests pass a fixed one ([decision 0002](../decisions/0002-video-metadata-backend.md#capture-date)).

## Large photos: raw memory and pixels

`ImageIOLargePhotoLoader` reads and decodes the photos for Loupe view:

- **It doesn't give ImageIO a path.** `CGImageSourceCreateWithURL` *maps* the file: it looks like memory, and macOS reads each page from the NAS when the code touches it. Such a read can't be canceled, and if it fails there is no error to catch but a signal (`SIGBUS`) that ends the app. So the loader reads the file with `pread` first and uses `CGImageSourceCreateWithData`.
- **`malloc` instead of `Data(count:)`** saves filling the memory with zeros. `Data(bytesNoCopy:count:deallocator:)` then takes the memory over without copying and frees it later. Only call it when the memory is filled: `Data` keeps up to 14 bytes inside itself, so for those it copies at once and frees the memory immediately. Writing to it afterwards damages other memory, and the app crashes somewhere else.
- **ImageIO doesn't report files that were cut off.** It returns a photo whose rest is gray, and `CGImageSourceGetStatus` says "complete". `ImageFileEnd` looks for the end of the file format itself.
- **`CGContext` with memory of our own** is the way to get pixels in a known format. Drawing into it converts the colors to its color space and brings HDR photos into standard range.
- `LargePhoto` carries plain pixels through the core, because `CGImage` belongs to the adapters. `makeCGImage()` in the app wraps the same bytes again without copying them.
- `MemoryPressureObserver` uses a *dispatch source*, which calls a function on an event from macOS. It stops when nothing holds the source anymore, so `AppEnvironment` keeps it.
- `SystemVolumeMonitor` listens to a `NotificationCenter` with a *selector*, the name of an `@objc` method. The center holds such an observer only weakly, so it stops when nothing holds it anymore, and nobody has to remove it. An observer added with a closure would have to be removed.
