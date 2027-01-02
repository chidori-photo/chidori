# Releasing chidori

How to install a new version on this Mac, and how to go back. The reasons and the version numbers are in [decision 0018](decisions/0018-versions-and-releases.md).

## Once: create the signing certificate

macOS remembers permissions, such as access to the NAS, for the certificate that signed an app. So every release uses the same one. It only has to exist on this Mac.

1. Open Keychain Access and choose Keychain Access > Certificate Assistant > Create a Certificate.
2. Enter a name, such as `chidori release`. Choose the identity type "Self Signed Root" and the certificate type "Code Signing".
3. Select "Let me override defaults", because the default certificate is only valid for a year. Set the validity period to 7300 days and keep the other defaults.
4. Tell the release script its name, in the main checkout or any worktree. Git keeps this setting in `.git/config`, which all worktrees share and which is never committed:

   ```sh
   git config chidori.signingIdentity "chidori release"
   ```

At the first release macOS asks whether `codesign` may use the key. Enter your password and choose Always Allow. The certificate doesn't have to be trusted. Keep it: with a new one, macOS asks for the permissions again.

## The first release

The first release starts with a new catalog. The one in `~/Library/Application Support/Chidori` was changed by development builds, so `just release` stops while it is there and chidori isn't installed. Check it for color labels you want to keep, then delete the folder or move it somewhere else. Do this only if you have never released chidori: afterwards, that folder holds your real catalog.

## Release

From a clean checkout or worktree of the latest `origin/main`:

```sh
just release
```

This takes the next number: 0.0.1 the first time, and 0.0.10 after 0.0.9. For a bigger step, such as the MVP, give the number: `just release 0.1.0`.

It runs `just check`, unless `just merge` noted that it passed for the same files and tools, which can be days ago (see [below](#when-the-check-is-left-out)), builds and signs the app, asks you to quit chidori if it is open, also without its window, backs up the catalog, installs the app in Applications, and creates the tag and the GitHub release.

Afterwards, chidori > About chidori says which version is installed, when it was made and its catalog number, and has a link to what is new in it, the page of its GitHub release. The time is when the app was built, not when its commit was made. A development build says "Development build" and its catalog number.

Its backup of the catalog is one of its own, on the Mac in the folder of the version that is replaced (see [below](#go-back)). It doesn't use the backup folder on the NAS or iCloud Drive, so it is made whatever is switched on in chidori's Settings, also with both off.

- **It stops before "Installed chidori":** nothing has changed. Fix what it names and run it again.
- **It stops after "Installed chidori":** the new version is installed and only the tag or the GitHub release is missing. Run the same command again from the same commit, even if `main` has moved on.
- **macOS says that your terminal was prevented from modifying apps:** allow it under System Settings > Privacy & Security > App Management, then run it again.

The three previous versions are in `~/Library/Application Support/Chidori Releases`, one folder each. Beside them stays the version with the newest backup from before each of the two newest changes of the catalog, however many releases follow. Its app can open that backup. If it brought the change itself but was never opened, it makes the change then. A folder holds the app, its crash symbols in `Chidori.app.dSYM`, and the backup of its catalog from when it was replaced, for example `chidori-0.0.2-catalog-v1-20270105T190000Z.sqlite`. Others are removed together with their crash symbols. The crash symbols of the installed version are at `~/Library/Application Support/Chidori.dSYM` until the next release has installed its app and moves them beside the old one. It moves them only if they belong to that version; otherwise it says so and removes them. If keeping crash symbols fails, the release goes on without them. `dwarfdump --uuid /Applications/Chidori.app/Contents/MacOS/Chidori` and `dwarfdump --uuid` on the matching `Chidori.dSYM/Contents/Resources/DWARF/Chidori` print the same UUID: the installed version's file is in `~/Library/Application Support/Chidori.dSYM`, and a kept version's is in `Chidori.app.dSYM` beside its app.

### When the check is left out

After a merge, `just merge` [notes on this Mac](CI.md#the-note-for-just-release) which files passed `just check` without a skipped test, and with which tools. If the release has exactly these files, the same macOS, Xcode, Swift, ffmpeg and ffprobe, no other files in `Sources`, `Packages` or `.swiftpm/configuration`, also none that Git ignores, and no file whose changes Git is told to overlook, it says "Left out just check" and when the check passed. In all other cases it runs the check, for example after a merge that changed only documents, because that is another set of files. To have it run in any case, delete the note first: `rm /tmp/chidori-merge-$UID/passed`. It doesn't compare packages that were edited in `.build/checkouts` or replaced with a mirror in SwiftPM's settings outside the checkout: after that, run `just check` yourself or delete the note. Everything else a release does stays the same.

### The icon

`scripts/build-app.sh` compiles `Assets/AppIcon/Chidori.icon` with Xcode's `actool`, and macOS draws it in the style that is chosen for all icons: light, dark, clear or tinted. To change the icon, open that file in Icon Composer, which comes with Xcode. `Assets/AppIcon/chidori-icon.svg`, which the README shows, is the same drawing in one piece, so change the shapes in both.

## Go back

This example goes back from 0.0.3 to 0.0.2. Quit chidori first.

```sh
cd ~/Library/"Application Support"/"Chidori Releases"
mkdir -p 0.0.3
mv /Applications/Chidori.app 0.0.3/
if [[ -e ../Chidori.dSYM ]]; then mv ../Chidori.dSYM 0.0.3/Chidori.app.dSYM; fi
if [[ -e 0.0.2/Chidori.app.dSYM ]]; then mv 0.0.2/Chidori.app.dSYM ../Chidori.dSYM; fi
mv 0.0.2/Chidori.app /Applications/
```

Open chidori. If it shows your library, you are done, and no labels are lost.

If it says that the catalog has changes it doesn't know, it needs a backup too. Labels added since that backup are then only in the folder set aside here, so if it isn't urgent, fixing the problem in a new release is better.

1. Choose the newest backup with a catalog number this version knows. The number is the `v1` in its name. The About window shows the version's own number, as in "Catalog v1, as in the names of backups", and so does this command:

   ```sh
   plutil -extract ChidoriCatalogNumber raw /Applications/Chidori.app/Contents/Info.plist
   ls */*.sqlite
   ```

2. Quit chidori and move the whole catalog folder aside. Never copy a backup over the catalog: after a crash, SQLite could apply leftover changes to it, and your newer labels would be gone.

   ```sh
   mv ../Chidori "../Chidori 0.0.3 set aside"
   ```

3. Put the backup into a new, empty folder:

   ```sh
   mkdir ../Chidori
   cp 0.0.2/chidori-0.0.2-catalog-v1-20270105T190000Z.sqlite ../Chidori/catalog.sqlite
   ```

The next release gets a number that was never used, here 0.0.4. It keeps the version you went back to.

## Restore a backup from the NAS

While Settings > Back up to a folder on the volume is on, chidori backs up the catalog once a day, and again after a lot of work, to the backup folder on the NAS. It keeps all backups of the last day with one, the newest of each of the four days with a backup before it and, if it isn't one of them, the one with the most labels, ratings, keywords and smart collections. The newest one whose name has no number is from before chidori counted them, and stays until you delete it. Settings shows the folder and when the last backup was made, also after you switched it off. If you back up to iCloud Drive, a newer one can be [there](#from-icloud-drive). Show Backups in Finder looks in both places, whatever is switched on. If chidori doesn't open or its settings are lost too, look for files named like the one below in the folder you chose. Use one if the catalog is lost or damaged. Changes made after it are lost.

Do this before you go on with a catalog that lacks something: its backups push out older ones. That is one a day: all of today stay until the first backup of a later day, and then only the newest of them. The restored catalog soon gets a backup of its own. The one with the most labels, ratings, keywords and smart collections stays, but only until the catalog has at least as many again. If you need more time, copy the backup somewhere else first.

1. In Finder, open the backup folder and choose the newest backup from before the problem. If chidori says that the catalog is damaged, Show Backups in Finder selects the newest one. If that is in iCloud Drive, see [below](#from-icloud-drive). The time in its name is in UTC: `chidori-20270105T190000Z-catalog-v1-1234-annotations.sqlite` was made on January 5, 2027 at 19:00 UTC and has 1234 labels, ratings, keywords, smart collections and the like. If the newest ones have fewer than an older one, some were lost or removed in between. Backups by versions 0.1.17 to 0.2.2 count only labels, ratings and keywords, so a newer one can have a higher number than those although some were lost. In the names of older backups the number is missing. chidori keeps the newest of those too, until you delete it: do that once you are sure that a newer backup has everything. Leave out files that end in `.unfinished`. The number after `catalog-v` must not be higher than the one in the About window.

2. Quit chidori and move the whole catalog folder aside, if there is one. Never copy a backup over the catalog: SQLite could apply leftover changes to it.

   ```sh
   cd ~/Library/"Application Support"
   mv Chidori "Chidori set aside"
   ```

3. Put the backup into a new, empty folder. Copy it, so that the one on the NAS stays:

   ```sh
   mkdir Chidori
   cp "/Volumes/<share>/<backup folder>/chidori-20270105T190000Z-catalog-v1-1234-annotations.sqlite" Chidori/catalog.sqlite
   ```

4. Open chidori and check your labels. If a message asks for a backup folder, choose it again. If it says that both backups are off, turn one on in Settings. Keep `Chidori set aside` until you are sure that you don't need it. Then choose Check for Changes to pick up what changed on the NAS since the backup.

### From iCloud Drive

If you back up to iCloud Drive, or did so earlier, and the NAS is lost or its backups are older, use the newest one from the folder `Chidori Backups` in iCloud Drive. On a new Mac, first sign in to iCloud, turn on iCloud Drive, and install chidori. Take the app from the backups of the old Mac, or release it again from the code. Its catalog number must be at least the one in the name of the copy.

Follow the steps above, with these differences:

- A cloud symbol next to the file in Finder means that it isn't on this Mac. Choose Download Now from its shortcut menu and wait until the symbol is gone.
- The command for step 3 is:

  ```sh
  cp ~/Library/"Mobile Documents/com~apple~CloudDocs/Chidori Backups/chidori-20270105T190000Z-catalog-v1-1234-annotations.sqlite" Chidori/catalog.sqlite
  ```

- If the Mac is the same as before, turn off Back up to iCloud Drive in chidori's Settings, or copy the file somewhere else, until you are sure that the restored catalog is the right one. Each new copy pushes out an old one there as well.

### An older backup than chidori keeps

chidori keeps only a few days. Older files exist only if a backup plan of the NAS itself covers chidori's backup folder. Until 2026-12-27 none did, so there is nothing from before that day. The plan has to name the folder on the NAS: a plan for the photos doesn't include it, and one for the Mac may leave out `Library`, with the catalog and iCloud Drive in it. After you choose another backup folder in Settings, change the plan too.

1. Restore one file of the backup folder, from a snapshot of the right day, into a **new folder**, in Ladderback on its Snapshots page. If that is a folder on the NAS, copy the file to the Mac. Never restore into chidori's backup folder: chidori would count the old files as its own and delete some of them.
2. Choose a file by the time and the number in its name, as above. Leave out files that end in `.unfinished`.
3. Follow the steps above, with the restored file in step 3.

An older catalog opens in a newer chidori, which upgrades it. What changed since then is lost, also labels and keywords, so keep `Chidori set aside`.

### If the catalog is missing or empty

If chidori had a catalog and its file is missing or empty, it doesn't make a new one. The window says so, with the time of the newest backup if it knows one. Nothing was changed, so first check whether the folder `Chidori` in `~/Library/Application Support` was only moved. Otherwise restore a backup with the steps above. `just release` also stops then, before it builds or installs anything.

If chidori remembers no catalog, the window only says that the file is empty. That is so after a first launch that was interrupted, and then you can start with an empty catalog. If you have used chidori before, restore a backup.

Start with an Empty Catalog is for giving up the old labels, keywords and smart collections. It deletes nothing: an empty file is moved to a folder named like `Set aside 20270105T190000Z`, beside the new catalog. The backup with the most of them stays until the new catalog has at least as many.

On a new Mac, or if chidori's settings are lost together with the catalog, it can't know that there was one and asks for the photo library as after a first installation. Restore the backup before you choose it.

## If chidori is missing from Applications

This happens if the Mac stopped in the middle of installing, or if you deleted the app. Your catalog isn't affected, so don't delete anything.

Look for the app in the folder of the version you used, in `~/Library/Application Support/Chidori Releases`, and move it back to Applications. Leave the crash symbols where they are: the next release sorts them out. If the app isn't there, use the newest version you find there, or take it out of the Trash. Then run the release again.
