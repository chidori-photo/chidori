# Other programs

## Running external tools with `Process`

`ThumbnailSpike` runs `ffprobe` and `ffmpeg` through Foundation's `Process`:

```swift
let process = Process()
process.executableURL = URL(fileURLWithPath: "/opt/homebrew/bin/ffprobe")
process.arguments = ["-v", "error", "-show_entries", "...", path]
process.standardOutput = Pipe()
try process.run()
let data = pipe.fileHandleForReading.readDataToEndOfFile()
process.waitUntilExit()
```

- Arguments are passed as an array (no shell), so paths with spaces or quotes are safe and no shell injection is possible.
- Reading a pipe before `waitUntilExit()` avoids deadlock when output fills the pipe buffer; for large output, drain stdout and stderr concurrently.
- In production, external processes belong behind a `ChidoriImaging` port/adapter, never on the main actor, with timeout/cancellation and a fallback tile when the binary is missing.
- Production code doesn't use `Process`: one thread can't wait for both pipes and the end of a `Process` together, and readers on a global queue may never start while other work blocks that queue's threads. `ProcessRunner` starts tools with the C function `posix_spawn` and does everything else on the thread that waits: a *kqueue* reports data in both pipes, the end of the process, a cancellation and the time limit to one loop. Another thread only wakes that loop, so cancellation is safe at any time.
- A run succeeds only if the process ended and both pipes were read to their end. Output that isn't complete at the time limit counts as a timeout. Each output has a fixed limit, so untrusted container tags cannot grow memory without bound: a tool that writes more is ended.
- To end a process, the runner sends SIGTERM, then SIGKILL if it hasn't ended after 200 ms. `waitpid` must be called for every process, or it stays behind as a *zombie*. `runBlocking` is for the threads of `NASReader`: a canceled tool ends at once, unless it waits for a stalled NAS. macOS can't end it then, not even after its timeout, so the time limit of `NASReader` applies instead.
- macOS doesn't end an app's processes when the app quits, and nobody would then watch their time limit. So `RunningProcesses` knows them all, and ends them in a function that it gave to `atexit`. AppKit quits with `exit`, which calls such functions; a crash or Force Quit doesn't.

## System UI actions: Reveal in Finder and external players

Media item actions are split between off-main resolution and main-actor AppKit calls:

- `ResolveMediaItemAction` (in `ChidoriServices`) reads the catalog item, checks missing/unsupported states, resolves the mounted volume path through a `MountPathLookup` and probes the file (`LocalMediaItemFileProbe`) through a `NASReader`, both of its own. So a stalled NAS ends the command with an error after the time limit. `findFolder(id:)` does the same for a folder of the tree, with the same lookup and reader.
- `AppModel` runs that in a `Task.detached` and keeps the task, one for photos and folders together (`runMediaAction`). When the user makes another photo active, a folder is opened, the library is refreshed or cleared, or the photo is gone from the view or its item stands for another one (`endMediaItemActionIfPhotoIsGone`), `mediaActionRevision` changes: its `didSet` cancels the task and lets the next command start. Canceling ends the wait for the file lookup, but not for the volume lookup, which all callers share: the old command goes on waiting for at most 60 s, and its result is dropped. Canceling can also come too late, so the model compares the revision again before it shows or opens the file.
- `SystemMediaItemActionPerformer` (in `ChidoriApp`) receives the resolved absolute path and runs AppKit work on the main actor: `NSWorkspace.activateFileViewerSelecting` for Reveal in Finder, and `NSWorkspace` async `open` with IINA preferred when installed.
- `URL(fileURLWithPath:)` doesn't look like file access, but it asks the disk whether the path is a folder. Always pass `isDirectory:` for a path on the NAS.
- Injected opener closures keep adapter tests free of real windows and installed apps.
