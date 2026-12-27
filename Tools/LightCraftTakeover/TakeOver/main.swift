import AppKit
import LightCraftTakeover

// Takes over keywords, labels, rejected photos, dates of import and smart collections from LightCraft
// into a copy of chidori's catalog (#470). Neither the library nor the catalog is changed. `place` and
// `back` then put that copy in place, and the old catalog back. README.md beside this folder says how.
//
// It prints numbers and file names, but no keywords or paths of photos, because those are the
// maintainer's own. They are in the folder of the run, which must stay outside of the repository.
var arguments = Array(CommandLine.arguments.dropFirst())
func openPrograms() -> [String] {
    [("chidori", "io.github.chidori-photo.chidori"), ("LightCraft", "ai.storyteller.lightcraft")]
        .filter { !NSRunningApplication.runningApplications(withBundleIdentifier: $0.1).isEmpty }.map(\.0)
}
@MainActor func take(_ option: String) -> Bool {
    let isThere = arguments.contains(option)
    arguments.removeAll { $0 == option }
    return isThere
}
func showUsage() -> Never {
    print("""
        usage: just take-over LIBRARY CATALOG FOLDER MOUNT_POINT... [--include-moved] [--start-clean]
               just take-over-check FOLDER/run-1
               just take-over place CATALOG FOLDER/run-1 --backups BACKUP_FOLDER
               just take-over back CATALOG FOLDER/run-1

        FOLDER         for all runs, outside of the repository and on the same disk as the library
        MOUNT_POINT    where LightCraft's paths have the volume of chidori's root folder, such as /Volumes/photos
        BACKUP_FOLDER  where chidori keeps its backups. The newest one must not be older than a day.
                       With --without-backup instead, nobody looks

        --include-moved  also take what photos have that are probably in another folder now. The report lists them first
        --start-clean    first remove all keywords, smart collections, their folders, labels and ratings from the copy
        """)
    exit(2)
}

if let command = arguments.first, ["place", "back"].contains(command) {
    move(command)
}
let includesMoved = take("--include-moved"), startsClean = take("--start-clean")
guard arguments.count >= 4, !arguments.contains(where: { $0.hasPrefix("-") }) else { showUsage() }

/// Puts a run in place, or takes it back.
@MainActor func move(_ command: String) -> Never {
    let withoutBackup = take("--without-backup")
    var backups: URL?
    if let option = arguments.firstIndex(of: "--backups"), option + 1 < arguments.count {
        backups = URL(filePath: arguments[option + 1], directoryHint: .isDirectory)
        arguments.removeSubrange(option...option + 1)
    }
    guard arguments.count == 3, !arguments.contains(where: { $0.hasPrefix("-") }) else { showUsage() }
    guard command == "back" || withoutBackup != (backups != nil) else {
        print("""
            Nothing was moved. Name the folder with chidori's backups, so that this program can look whether there is a fresh one:
            just take-over place CATALOG FOLDER/run-1 --backups BACKUP_FOLDER
            Or look yourself, and write --without-backup instead.
            """)
        exit(2)
    }
    var hasSaid = false
    let swap = CatalogSwap(
        catalog: URL(filePath: arguments[1]), run: URL(filePath: arguments[2], directoryHint: .isDirectory), backups: backups,
        say: { text in
            print(text)
            hasSaid = true
        },
        // LightCraft has nothing to do with this.
        openPrograms: { openPrograms().filter { $0 == "chidori" } })
    do {
        if command == "place" {
            print("""
                The new catalog is in place. The one from before is in:
                \(try swap.putInPlace().path)
                Start chidori and look at it. If something is wrong, quit it and use "back" instead of "place".
                Keep that folder until you are sure. Only you delete it. chidori's own backups from before are gone after five days.
                """)
        } else {
            print("""
                The catalog from before is back. The other one, with everything that you did in chidori since, is in:
                \(try swap.goBack().path)
                """)
        }
        exit(0)
    } catch SwapRefusal.unfinished(let state) {
        print(explanation(of: SwapRefusal.unfinished(state)))
    } catch {
        print(hasSaid ? "Nothing else was moved." : "Nothing was moved.", explanation(of: error))
    }
    exit(1)
}

let folder = URL(filePath: arguments[2], directoryHint: .isDirectory)
let takeover = Takeover(
    library: URL(filePath: arguments[0], directoryHint: .isDirectory), catalog: URL(filePath: arguments[1]),
    folder: folder, mountPoints: Array(arguments[3...]), includesMoved: includesMoved, startsClean: startsClean)
do {
    let start = ContinuousClock.now
    var last: Takeover.Step?
    let (run, report) = try takeover.run(openPrograms: openPrograms) { step in
        guard step != last else { return }
        last = step
        print("\(ContinuousClock.now - start): \(step)")
    }
    print("""
        \(ContinuousClock.now - start): done
        found: \(report[.found].all), moved: \(report[.moved].all), taken before: \(report[.takenBefore].all) of \(report.photos)
        smart collections: \(report.collections.count { $0.state == .new }) taken, \(report.collections.count { $0.state == .refused }) refused, \
        \(report.collections.count { $0.state == .new && !$0.differences.isEmpty }) find other photos than in LightCraft, \
        \(report.collections.count { $0.state == .new && $0.hasNothingCompared }) have no photo that could be compared
        Read \(run.lastPathComponent)/\(Takeover.File.reportText) in the folder. The catalog itself is unchanged.
        """)
} catch {
    print("Nothing was taken over, and nothing was changed.", explanation(of: error))
    exit(1)
}
