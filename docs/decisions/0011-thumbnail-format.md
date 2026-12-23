# 0011: Thumbnail format and generation

- **Status:** Accepted — 2026-12-20.
- **Decides:** the thumbnail format open decision in [docs/ROADMAP.md](../ROADMAP.md) (domain invariant D18).

## Decision

- Thumbnails are **JPEG**, baseline, quality about 0.8, longest side 512 px, no alpha.
- **Stills:** generate with ImageIO, reusing an embedded preview or thumbnail when ImageIO offers one; otherwise decode and downsample once. Never upscale.
- **Videos:** extract one poster frame with ffmpeg (`-frames:v 1`, scaled to the thumbnail spec, rotation-aware).
- Generation is on demand and visible cells first, with prefetch and cancellation. The format and spec version are part of the cache key; if a larger cell size is needed later, add a new spec version rather than overwriting cached files.
- HEIC is not used for thumbnails for now.

## Why

JPEG encodes and decodes fastest, is universally available, and is plenty at 512 px; HEIC would save space but adds complexity without a meaningful quality gain at thumbnail size. ImageIO and ffmpeg already cover every supported still and video format.

## Known and accepted

Videos whose pixels aren't square get squashed thumbnails. Phones don't record such videos.
