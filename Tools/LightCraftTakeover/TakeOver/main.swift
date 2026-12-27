import AppKit
import LightCraftTakeover

// Takes over keywords, labels, rejected photos, dates of import and smart collections from LightCraft
// into a copy of chidori's catalog (#470). Neither the library nor the catalog is changed. `place` and
// `back` then put that copy in place, and the old catalog back. README.md beside this folder says how.
//
// It prints numbers and file names, but no keywords or paths of photos, because those are the
// maintainer's own. They are in the folder of the run, which must stay outside of the repository.
var arguments = Array(CommandLine.arguments.dropFirst())
let includesMoved = arguments.contains("--include-moved")
let startsClean = arguments.contains("--start-clean")
arguments.removeAll { ["--include-moved", "--start-clean"].contains($0) }
func openPrograms() -> [String] {
    [("chidori", "io.github.chidori-photo.chidori"), ("LightCraft", "ai.storyteller.lightcraft")]
        .filter { !NSRunningApplication.runningApplications(withBundleIdentifier: $0.1).isEmpty }.map(\.0)
}

if arguments.count == 3, let command = arguments.first, ["place", "back"].contains(command) {
    let swap = CatalogSwap(
        catalog: URL(filePath: arguments[1]), run: URL(filePath: arguments[2], directoryHint: .isDirectory),
        // LightCraft has nothing to do with this.
        openPrograms: { openPrograms().filter { $0 == "chidori" } })
    do {
        if command == "place" {
            print("""
                The new catalog is in place. The one from before is in:
                \(try swap.putInPlace().path)
                Start chidori and look at it. If something is wrong, quit it and use "back" instead of "place".
                """)
        } else {
            print("""
                The catalog from before is back. The other one, with everything that you did in chidori since, is in:
                \(try swap.goBack().path)
                """)
        }
        exit(0)
    } catch {
        print("Nothing was moved.", explanation(of: error))
        exit(1)
    }
}
guard arguments.count >= 4, !arguments.contains(where: { $0.hasPrefix("-") }) else {
    print("""
        usage: just take-over LIBRARY CATALOG FOLDER MOUNT_POINT... [--include-moved] [--start-clean]
               just take-over-check FOLDER/run-1
               just take-over place CATALOG FOLDER/run-1
               just take-over back CATALOG FOLDER/run-1

        FOLDER       for all runs, outside of the repository and on the same disk as the library
        MOUNT_POINT  where LightCraft's paths have the volume of chidori's root folder, such as /Volumes/photos

        --include-moved  also take what photos have that are probably in another folder now. The report lists them first
        --start-clean    first remove all keywords, smart collections, their folders, labels and ratings from the copy
        """)
    exit(2)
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

/// What the maintainer can do about it.
func explanation(of error: any Error) -> String {
    switch error {
    case TakeoverRefusal.keywordNames(let problems):
        "\(problems.count) keywords can't have the same name in chidori. They are in keywords-to-rename.txt in the folder. "
            + "Rename them in LightCraft, or write them into leave-out.txt."
    case TakeoverRefusal.unknownKeywordsToLeaveOut(let lines):
        "\(lines.count) lines in leave-out.txt aren't a keyword of the library: \(lines.joined(separator: ", "))."
    case TakeoverRefusal.catalogOpen:
        "Some program has the catalog open. Quit chidori, and start this again."
    case TakeoverRefusal.catalogWithoutLogs:
        "The catalog can't be read, because the files catalog.sqlite-wal and catalog.sqlite-shm aren't next to it. "
            + "Start and quit chidori once, which makes them. Then start this again."
    case TakeoverRefusal.takenIsMissing:
        "This catalog comes from an earlier run, but there is no \(Takeover.File.taken) in the folder. "
            + "Without it, everything that was removed in chidori since would come back. "
            + "Copy it from the folder of the run that was put in place, such as run-1/\(Takeover.File.taken), into the folder itself."
    case TakeoverRefusal.notTheCatalogOfTheLastRun:
        "The catalog and \(Takeover.File.taken) in the folder aren't from the same run. "
            + "Put the one there that is in the folder of the run that this catalog came from. "
            + "If it didn't come from any run, move the one in the folder elsewhere."
    case TakeoverRefusal.programsOpen(let names), SwapRefusal.programsOpen(let names):
        "Quit \(names.joined(separator: " and ")) first."
    case SwapRefusal.notARun: "That isn't the folder of a run, such as run-1."
    case SwapRefusal.notChecked: "This run wasn't checked yet: just take-over-check FOLDER/run-1"
    case SwapRefusal.checkFailed: "The check of this run failed. check.txt in its folder says why."
    case SwapRefusal.changedSinceTheCheck(let name): "\(name) isn't the file that was checked. Let it be checked again, or make a new run."
    case SwapRefusal.catalogChanged:
        "The catalog was changed since this run made its copy, and the changes would be lost. Opening chidori can be enough for that. Make a new run."
    case SwapRefusal.alreadyInPlace: "This run is in place already."
    case SwapRefusal.notInPlace: "This run isn't in place, so there is nothing to take back."
    case SwapRefusal.anotherRunInPlace: "Another run was put in place since. Take that one back first."
    default: "\(error)"
    }
}
