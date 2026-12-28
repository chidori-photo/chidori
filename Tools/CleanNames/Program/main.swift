import AppKit
import CleanNames
import LightCraftTakeover

// Finds out what can get a clean name on the NAS, and gives a copy of chidori's catalog the same names (#970).
// README.md beside this folder has the steps. It prints numbers, but no names of files, because those are the
// maintainer's own. They are in the folder of the run, which must stay outside of the repository.
let arguments = Array(CommandLine.arguments.dropFirst())
func openPrograms() -> [String] {
    NSRunningApplication.runningApplications(withBundleIdentifier: "io.github.chidori-photo.chidori").isEmpty ? [] : ["chidori"]
}
func showUsage() -> Never {
    print("""
        usage: just clean-names prepare CATALOG LISTING FOLDER
               just clean-names apply RUN LOG LISTING_AFTER
               just clean-names-check RUN
               just clean-names place CATALOG RUN --backups BACKUP_FOLDER
               just clean-names back CATALOG RUN

        LISTING, LOG, LISTING_AFTER  from clean_names.py on the NAS
        FOLDER         for all runs, outside of the repository, and not the one of the takeover from LightCraft
        RUN            the folder that prepare has printed
        BACKUP_FOLDER  where chidori keeps its backups. The newest one must not be older than a day.
                       With --without-backup instead, nobody looks

        All are whole paths, which begin with a slash or with ~/.
        """)
    exit(2)
}

var hasSaid = false
@MainActor func swap(backups: URL?) throws -> CatalogSwap {
    try NamesRun.swap(
        catalog: NamesRun.file(arguments[1]), run: NamesRun.file(arguments[2], isFolder: true), backups: backups,
        say: { text in
            print(text)
            hasSaid = true
        },
        openPrograms: openPrograms)
}

do {
    switch (arguments.first, arguments.count) {
    case ("prepare", 4):
        let prepared = try NamesRun.prepare(
            catalog: NamesRun.file(arguments[1]), listing: NamesRun.file(arguments[2]), folder: NamesRun.file(arguments[3], isFolder: true),
            openPrograms: openPrograms)
        print("""
            \(prepared.renames) can be renamed, and \(prepared.kept) keep their names.
            \(prepared.itemsWithNewPath) photos and videos get another path. \(prepared.changedCollections) smart collections would find other photos.
            Nothing was changed. The folder of this run is:
            \(prepared.folder.path)
            Read report.txt there, and take renames.jsonl from there to the NAS.
            Don't open chidori until the new catalog is in place.
            """)
    case ("apply", 4):
        let (items, folders, kept) = try NamesRun.apply(
            run: NamesRun.file(arguments[1], isFolder: true), log: NamesRun.file(arguments[2]), listingAfter: NamesRun.file(arguments[3]))
        print("""
            \(items) photos and videos and \(folders) folders have their new names in the copy of the catalog. \(kept) weren't renamed on the NAS.
            chidori's catalog is unchanged. Read report-after.txt in the folder of the run, and let it be checked: just clean-names-check \(arguments[1])
            """)
    case ("place", 5) where arguments[3] == "--backups", ("place", 4) where arguments[3] == "--without-backup":
        print("""
            The new catalog is in place. The one from before is in:
            \(try swap(backups: arguments.count == 5 ? NamesRun.file(arguments[4], isFolder: true) : nil).putInPlace().path)
            Start chidori and look at it. Keep that folder until you are sure.
            """)
    case ("back", 3):
        print("""
            The catalog from before is back. The other one, with everything that you did in chidori since, is in:
            \(try swap(backups: nil).goBack().path)
            Don't open chidori before the names on the NAS are taken back too: clean_names.py undo
            """)
    default: showUsage()
    }
} catch {
    // This one says itself what was done.
    if case SwapRefusal.unfinished = error {} else { print(hasSaid ? "Nothing else was changed." : "Nothing was changed.") }
    print(explanationOfNames(error))
    exit(1)
}
