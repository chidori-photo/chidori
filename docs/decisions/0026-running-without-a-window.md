# 0026: chidori goes on without its window

- **Status:** Accepted — 2026-12-26. Built.
- **Date:** 2026-12-26
- **Decides:** what closing the window does, and who owns the work that takes hours ([#585](https://github.com/chidori-photo/chidori/issues/585)).

## Context

- Indexing, checks for changes and backups run for hours. Nobody has to watch them.
- macOS quits an app with a single `Window` scene when that window closes. Nobody had decided that; it is the default.
- The work belonged to a view. SwiftUI cancels a view's `.task` when its window closes. Keeping only the app alive would have silently stopped checks and backups.

## Decision

1. **The app owns the work, the window only shows it.** `LibraryAppDelegate` starts `AppModel.work()` once after the launch: opening the library, the loop for due checks and the one for backups. It ends when chidori quits. A view starts only what it needs for showing something.
2. **The window really closes,** and chidori stays in the Dock. ⌘Q quits as before, with the same wait for labels and keywords.
3. **One window.** The Dock, opening chidori again and the Window menu bring it back. It also opens at every launch, whether or not it was closed before.
4. **What the user sees is in the model,** so it comes back: the folder, the filter, the selection, the place in the grid and the filmstrip, a large photo and Undo. macOS remembers the size and the place of the window.
5. **Without the window,** no thumbnails are loaded, and the decoded ones are released. Nor does chidori look for what fits an open smart collection ([decision 0023](0023-smart-collections.md)): it does so once the window is back, if something changed.
6. **Messages wait for the window.** VoiceOver says what is new when the window is back, because only then can the user read it and do something about it. Back Up Now is answered at once, because the user has just asked for it, and so is what the user does in the Settings window. While that is open, it also says at once that the catalog is damaged. The window repeats none of this.
7. **Menu items that need the window are gray.** That is everything about the photos, the selected folders and the panels, and every action that asks a question in the window. Checking for changes, pausing, resuming, stopping, retrying failed folders, looking for the volume and backing up need none.
8. **A folder panel belongs to the window that asked for it.** Folders to index are chosen in the main window, so that item is gray without it. The backup folder is chosen in the settings, which work alone.
9. **macOS is told while chidori works** ([#586](https://github.com/chidori-photo/chidori/issues/586)). From the first of an index job, a check for changes or a backup to the end of the last one, chidori holds one activity (`ProcessInfo.beginActivity`), with or without a window. A check that makes way for something else still counts. Idle, waiting for the NAS to come back or with a paused job, chidori holds none. The Mac still goes to sleep by itself: `userInitiatedAllowingIdleSystemSleep`.

10. **The Dock icon has a bar while an index job runs** ([#753](https://github.com/chidori-photo/chidori/issues/753)), because without the window nothing else shows that chidori is busy. The maintainer asked for it on 2026-12-26.
    - **Only for index jobs.** Checks run every day and can take hours, so the bar would be there most of the time. Backups are left out too.
    - **It never moves back.** Nobody knows how many folders there are until the job has read them. So the bar doesn't show how many of the known ones are done: with 20 folders of 100 each, it would stand at about 85% after the first one and wait there. Each known folder has an equal part of the bar, and the subfolders found in it share that part. With only one known folder there is no bar.
    - **A paused job leaves it,** with a pause sign. That includes the pauses that chidori makes itself, such as when the NAS goes away. After resuming, the rest of the job fills the rest of the bar. chidori doesn't store where it was, so after quitting, a paused job has no bar until it is resumed, and then a new one.
    - **When the job is done, abandoned or stops unexpectedly,** the usual icon is back. In the last case the job can still be resumed, and then has a new bar. An error of anything else, such as choosing other folders while the job is paused, leaves the bar.
    - **At most one change a second,** and none if the icon would look the same.
    - **chidori draws the whole icon meanwhile,** because macOS offers nothing else. macOS gives the app its icon in the style chosen for all icons, so clear and tinted ones stay as they are. Tried on macOS 27.4 with a small app that was started in each style. Not tried: another style chosen while the bar is there.

## Why macOS is told

macOS slows an app down that nobody can see (App Nap). Measured on 2026-12-26 on an Apple M5 Pro with macOS 27.4, with a small app of its own and made-up files. Two copies ran at the same moment with hidden windows, one with an activity, then with the roles swapped, two half minutes each. Other builds kept the Mac busy (load 17 to 48). In all 12 comparisons, the copy without an activity was slower:

| Work | Without | With | Slower by |
|---|---:|---:|---:|
| Like indexing: 16 reads at once from a server that takes 20 ms, one writer to SQLite | 448 files/s | 492 files/s | 9% |
| Like a backup: copying and hashing 1 GB on the SSD | 222 MB/s | 255 MB/s | 13% |
| Hashing files of 128 KB from the SSD, 4 at once | 10,600 files/s | 13,200 files/s | 20% |

- **It varies.** The first run of the last kind took two to four times as long without an activity. On a quieter Mac it was 12%, and the kinds like indexing and a backup showed no clear difference.
- **A real index job gains less,** because the NAS takes about ten times as long for a read as this server.
- **Timers** aren't the problem: without an activity and a window, the two of 5 minutes fired at most 0.6 seconds late. So the loops that look for due checks and backups need none.
- **What this shows:** two copies competed on a busy Mac, so it is more about which one macOS prefers than about how slow chidori is alone. The small app for it isn't kept.
- **Not covered,** because it is short or needs the window anyway: sorting, thumbnails, and what happens at launch.
- **Not measured:** the window in front, because the screen was locked. App Nap then also slowed the app down while its window was open.

### On the NAS, that activity wasn't enough

Found on 2026-12-29 ([#1053](https://github.com/nledford/chidori/issues/1053)). While no part of chidori's window was visible, chidori 0.2.1 read 8 to 9 fingerprints a second, and 30 to 77 while some of it was. The system log shows why (`Set AppNap state` of `runningboardd`): the activity keeps macOS from slowing down timers and from the lowest priority, but not from slowing down files (`disk`) and the processor (`cpu`). All threads then run at priority 20 instead of 31, and each call to the NAS takes about half a second.

A small app with a window that nobody could see read 192 KB of each photo from the same NAS, 8 at once, with other work on the Mac:

| Activity | Files a second | After about 30 seconds | Slowed down |
|---|---:|---:|---|
| none | 9 to 12 | 4 | everything, priority 4 |
| `.userInitiatedAllowingIdleSystemSleep`, as until then | 25 to 34 | **7** | files and processor, priority 20 |
| the same with `.latencyCritical` | 27 to 35 | 30 | nothing |
| `.userInteractive` without keeping the Mac awake | 24 to 36 | 53 | nothing |

So chidori adds `.latencyCritical` while it works. The second column depends on the photos and on what else the Mac does; only the change after 30 seconds counts. Apple means this option for sound and video, because it costs energy. chidori holds it only while it works, and is done several times sooner. Idle, it may nap as before.

- **Not chosen:** turning App Nap off for the whole app (`NSAppSleepDisabled`), which also works, but would hold while chidori has nothing to do.
- **Not measured yet:** chidori itself with it, and how much battery it takes.

## Not chosen

- **Hiding the window** instead of closing it. It needs less at first, but means getting between SwiftUI and its window, and the work would still depend on a view.
- **Keeping the Mac awake** for a job that takes hours. Whether a Mac on battery or at night goes to sleep is up to its settings. If the NAS is disconnected meanwhile, the job pauses and nothing is lost, but I have to resume it. Sleep during a job was never tested ([decision 0016](0016-nas-connection-checks.md)).
- **An item in the menu bar.** Nobody asked for one.
- **A badge with a number on the Dock icon.** It looks as if something waited for the user, as in Mail.

## What doesn't come back

Views keep these for themselves. SwiftUI keeps the views of a closed window ([#1102](https://github.com/chidori-photo/chidori/issues/1102)), but doesn't promise it, and with new ones these would start anew, as after opening chidori: which folders are expanded in the tree, whether the sidebar is hidden and how wide it is, and which part of a photo is in view at 100%.
