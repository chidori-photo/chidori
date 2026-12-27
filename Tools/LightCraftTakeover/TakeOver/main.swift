import AppKit
import LightCraftTakeover

// Takes over keywords, labels, rejected photos, dates of import and smart collections from LightCraft
// into a copy of chidori's catalog (#470). Neither the library nor the catalog is changed.
//
// It prints numbers and file names, but no keywords or paths of photos, because those are the
// maintainer's own. They are in the folder of the run, which must stay outside of the repository.
var arguments = Array(CommandLine.arguments.dropFirst())
let includesMoved = arguments.contains("--include-moved")
let startsClean = arguments.contains("--start-clean")
arguments.removeAll { ["--include-moved", "--start-clean"].contains($0) }
guard arguments.count >= 4, !arguments.contains(where: { $0.hasPrefix("-") }) else {
    print("""
        usage: TakeOverFromLightCraft LIBRARY CATALOG FOLDER MOUNT_POINT... [--include-moved] [--start-clean]

        FOLDER       for all runs, outside of the repository and on the same disk as the library
        MOUNT_POINT  where LightCraft's paths have the volume of chidori's root folder, such as /Volumes/photos

        --include-moved  also take what photos have that are probably in another folder now. The report lists them first
        --start-clean    first remove all keywords, smart collections, their folders, labels and ratings from the copy
        """)
    exit(2)
}

func openPrograms() -> [String] {
    [("chidori", "io.github.chidori-photo.chidori"), ("LightCraft", "ai.storyteller.lightcraft")]
        .filter { !NSRunningApplication.runningApplications(withBundleIdentifier: $0.1).isEmpty }.map(\.0)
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
        \(TakeoverReport.nextSteps.map { $0 + "." }.joined(separator: "\n"))
        """)
} catch {
    print("Nothing was taken over, and nothing was changed.")
    switch error {
    case TakeoverRefusal.keywordNames(let problems):
        print("\(problems.count) keywords can't have the same name in chidori. They are in keywords-to-rename.txt in the folder.",
              "Rename them in LightCraft, or write them into leave-out.txt.")
    case TakeoverRefusal.unknownKeywordsToLeaveOut(let lines):
        print("\(lines.count) lines in leave-out.txt aren't a keyword of the library.")
    case TakeoverRefusal.catalogOpen:
        print("Some program has the catalog open. Quit chidori, and start this again.")
    case TakeoverRefusal.catalogWithoutLogs:
        print("The catalog can't be read, because the files catalog.sqlite-wal and catalog.sqlite-shm aren't next to it.",
              "Start and quit chidori once, which makes them. Then start this again.")
    case TakeoverRefusal.takenIsMissing:
        print("This catalog comes from an earlier run, but there is no \(Takeover.File.taken) in the folder.",
              "Without it, everything that was removed in chidori since would come back.",
              "Copy it from the folder of the run that was put in place, such as run-1/\(Takeover.File.taken), into the folder itself.")
    case TakeoverRefusal.notTheCatalogOfTheLastRun:
        print("The catalog and \(Takeover.File.taken) in the folder aren't from the same run.",
              "Put the one there that is in the folder of the run that this catalog came from.",
              "If it didn't come from any run, delete the one in the folder.")
    default: print(error)
    }
    exit(1)
}
