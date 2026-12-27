# 0002: Video metadata and poster-frame backend

- **Status:** Accepted — 2026-12-20.
- **Decides:** the Before-M0 video metadata and poster-frame backend open decision in [docs/ROADMAP.md](../ROADMAP.md), and resolves the follow-up in [decision 0001](0001-media-handling.md).

## Decision

Use `ffprobe` for technical video metadata (duration, dimensions, codec, capture date) and `ffmpeg` for poster-frame extraction (`ffmpeg` is installed at `/opt/homebrew/bin/ffmpeg`, `ffprobe` at `/opt/homebrew/bin/ffprobe`). Both are invoked from `ChidoriImaging` behind a video-port adapter; the binaries' paths are configurable, and if they are missing a video item falls back to a generic tile without blocking the catalog. External processes never run on the main actor and support cancellation and timeouts.

If the app is ever distributed beyond the maintainer's Mac, bundling and licensing of the ffmpeg build must be revisited. For personal, non-commercial use the Homebrew-installed tools are accepted.

### Capture date

*Added 2026-12-22 ([#176](https://github.com/chidori-photo/chidori/issues/176)).* A capture date is the local clock time at capture, stored in milliseconds as if that clock showed UTC. Photos already work this way, because EXIF `DateTimeOriginal` has no time zone. A video's capture date is the first of these it has:

1. the clock time in `com.apple.quicktime.creationdate`, ignoring its offset;
2. the clock time in `creation_time`, if that has an offset other than UTC;
3. `creation_time` in UTC, converted with the Mac's time zone and the daylight saving rule of that date.

`ffprobe` is asked for these two tags only. A malformed Apple tag is ignored and the next rule applies. Without a valid Apple tag, a malformed `creation_time` fails the read. With one, `creation_time` isn't checked: ffmpeg can write it twice when it copies an iPhone video, and ffprobe then joins the two values into one that can't be read.

### Size

*Added 2026-12-27 ([#948](https://github.com/chidori-photo/chidori/issues/948)).* Phones store an upright video lying on its side, with a note to turn it. `ffprobe` is asked for that turn too, and at 90 or 270 degrees chidori swaps width and height, as ffmpeg does for the still picture. Only the upright size is saved, not the turn. Any other turn, or one that can't be read, leaves the size as it is.

A video that was indexed before keeps its old size until its file is read again. Checks for changes don't read a file that hasn't changed, so choose Reindex Folder for its folder. Labels, ratings and keywords stay. Until then, a copy of such a video that is indexed now has another size in the catalog, so the two aren't read before other photos [as possible copies](0017-folder-states-and-missing-files.md#copies-first), but with the rest.

## Why

AVFoundation decodes MP4/M4V/MOV natively but not MKV, and MKV is the video format observed in the library. Playback opens in an external player such as IINA; the catalog only needs technical metadata and a poster frame, which ffprobe/ffmpeg provide for every recognized video container.

Storing real UTC for videos put them hours away from photos taken at the same moment. Photos can't be converted to UTC, because most don't say where they were taken, so videos follow the photos.

Known limits: a video from a trip that recorded only UTC gets the Mac's local time instead of the trip's, and a camera that writes local time into the UTC field stays off by the UTC offset. The conversion uses the time zone the Mac had when chidori started; capture dates already in the catalog don't change with it.
