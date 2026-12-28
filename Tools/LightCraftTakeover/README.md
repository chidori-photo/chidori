# Taking over from LightCraft

Moves what photos have in LightCraft into chidori, once ([#470](https://github.com/chidori-photo/chidori/issues/470)): keywords, labels of photos and folders, rejected photos, dates of import and smart collections. It never changes the LightCraft library or a photo, and doesn't need the NAS. It writes into a copy of chidori's catalog. The real catalog stays as it is until you put that copy in place, and is kept then.

A trial and the real run are the same. Do as many trials as you like.

## Before the first run

1. In chidori, index the folders that you want to have something. A later run takes the rest.
2. In LightCraft, choose File > Optimize Library.
3. Quit both programs.
4. Choose a folder for the runs. It has to be outside of this repository and on the same disk as the LightCraft library, such as `~/Takeover`. It needs about three times the space of chidori's catalog for each run.

In Terminal, in this repository:

```sh
library=~/Pictures/"<LightCraft library>"
catalog=~/Library/"Application Support"/Chidori/catalog.sqlite
runs=~/Takeover
```

## A trial

1. Start the run. `/Volumes/<share>` is where the Mac shows the NAS, as in LightCraft's paths. Name each one if there were several.

   ```sh
   just take-over "$library" "$catalog" "$runs" /Volumes/<share> --start-clean
   ```

   - `--start-clean` first removes all keywords, smart collections, collection folders, labels and ratings that chidori has, in the copy. Leave it out as soon as chidori has something that you want to keep, so in every run after the real one.
   - `--include-moved` also takes what photos had that are probably in another folder now. Read the list of them first.

2. If it stops because of names of keywords, change those in `keywords-to-rename.txt` in LightCraft, or write them into `leave-out.txt`. Both files are in the folder for the runs.

3. Let the run be checked. A second program, which shares no code with the first, reads the run's copy of the LightCraft library and works out what the new catalog has to have, and what is noted for later runs. It says PASSED or FAILED.

   ```sh
   just take-over-check "$runs/run-1"
   ```

   It works out rules of smart collections about labels, rejected photos, keywords and their number, paths and other collections once more. Others, such as those about dates, only the first program has compared. The first line says how many that are, and the list below names each with the reason. Look at those in chidori.

4. Read `run-1/report.txt`: what was taken, what wasn't and why, and what you have to decide. `report-complete.txt` has the whole lists.

5. To change something, such as keywords to leave out, do it and start again. Each run gets its own folder: `run-2`, `run-3` and so on. You can delete the folders of trials.

## The real run

1. Make a fresh backup: open chidori, choose Back Up Now in Settings, and wait until it is done. Then quit chidori.
2. Do a last run and its check as above, and don't open chidori after it. If chidori writes anything to the catalog, such as when it looks for changes on the NAS, the run is refused. Then do it again.
3. Put it in place. Name the folder with chidori's backups, which Settings shows. The program looks whether the newest one is from the last day.

   ```sh
   just take-over place "$catalog" "$runs/run-3" --backups "/Volumes/<share>/<backup folder>"
   ```

   The folder `Chidori` in `Application Support` is now called `Chidori before LightCraft run-3`, and a new one has the new catalog. If the NAS can't be reached, look at the backup yourself and write `--without-backup` instead.
4. Open chidori and look at your photos, keywords and smart collections.

It refuses while chidori runs, if the catalog was changed since the run, if the check failed or wasn't done, and without a fresh backup. Then nothing is moved.

## Going back

Quit chidori, then:

```sh
just take-over back "$catalog" "$runs/run-3"
```

The catalog from before is in place again. The other one, with everything that you did in chidori since, is in `Chidori with LightCraft run-3`. Nothing is deleted.

**Not after files on the NAS got clean names** ([`Tools/CleanNames`](../CleanNames/README.md)): the catalog from before has their old names, and nothing here notices that. Take those back first, on the NAS and in the catalog.

chidori doesn't know the keywords anymore that only the other catalog has, so ⇧K may have none until you choose one again. New ones never get the number of one of those, so ⇧K and the keywords used last can't mean another keyword.

## If `place` or `back` was interrupted

Such as by a power cut. `Chidori` always has a whole catalog, the old one or the new one, and nothing is lost. Start the same command once more. It finishes what was begun or undoes it, and says which catalog is in place and where the other one is. Until then, no run starts. Don't move or rename the folders yourself.

## Afterwards

- **Keep the LightCraft library.** Crops and other edits are only there.
- **Don't move or rename files on the NAS** until chidori has read the fingerprints of these photos. The report says how long that takes at least.
- Add keywords only in chidori from now on.
- **Keep `Chidori before LightCraft run-3`** until you are sure that nothing is missing. It stays until you delete it, and no program does that for you. chidori's own backups don't replace it: each day pushes out an old one, so after five days all of them have the new catalog.
- For folders that you index later, do another run and check, without `--start-clean`, and put it in place. It brings back nothing that you removed in chidori.

`Tools/CleanNames` uses parts of this tool, so delete that one first. Once all is done, delete this tool with its tests, `createKeywords` and `allItemIDs(inSmartCollection:)` in the catalog, both recipes in the Justfile, its targets in `Package.swift`, and its lines in `docs/`.
