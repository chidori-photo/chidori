# 0002: Video metadata and poster-frame backend

- **Status:** Accepted — 2026-12-20.
- **Decides:** the Before-M0 video metadata and poster-frame backend open decision in [docs/ROADMAP.md](../ROADMAP.md), and resolves the follow-up in [decision 0001](0001-media-handling.md).

## Decision

Use `ffprobe` for technical video metadata (duration, dimensions, codec, capture date) and `ffmpeg` for poster-frame extraction (`ffmpeg` is installed at `/opt/homebrew/bin/ffmpeg`, `ffprobe` at `/opt/homebrew/bin/ffprobe`). Both are invoked from `ChidoriImaging` behind a video-port adapter; the binaries' paths are configurable, and if they are missing a video item falls back to a generic tile without blocking the catalog. External processes never run on the main actor and support cancellation and timeouts.

If the app is ever distributed beyond the maintainer's Mac, bundling and licensing of the ffmpeg build must be revisited. For personal, non-commercial use the Homebrew-installed tools are accepted.

## Why

AVFoundation decodes MP4/M4V/MOV natively but not MKV, and MKV is the video format observed in the library. Playback opens in an external player such as IINA; the catalog only needs technical metadata and a poster frame, which ffprobe/ffmpeg provide for every recognized video container.
