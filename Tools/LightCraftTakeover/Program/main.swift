import Foundation
import LightCraftTakeover

// Reads a LightCraft library and says how much is in it (#470). It takes over nothing yet.
//
// It only prints numbers, no names or paths, because they are the maintainer's own.
//
// The copy of the library stays in the new folder, also if the run is stopped (Control-C, a crash,
// the Mac turned off). Delete that folder afterwards: the next run refuses one that exists, and as
// soon as LightCraft writes its library anew, the copy takes up as much space as the old one had.
// Only a refused library leaves none. The library itself is never changed.
let arguments = CommandLine.arguments.dropFirst()
guard arguments.count == 2, let library = arguments.first, let copy = arguments.last else {
    print("""
        usage: ReadLightCraft LIBRARY NEW_FOLDER_FOR_THE_COPY
        Delete the new folder afterwards, also if you stopped the run: the copy stays in it.
        """)
    exit(2)
}
do {
    let start = ContinuousClock.now
    let library = try LightCraftLibrary(
        cloning: URL(filePath: library, directoryHint: .isDirectory), to: URL(filePath: copy, directoryHint: .isDirectory))
    var withKeywords = 0, withStars = 0, withLabel = 0, rejected = 0
    try library.forEachPhoto { photo in
        if !photo.keywords.isEmpty { withKeywords += 1 }
        if photo.rating > 0 { withStars += 1 }
        if photo.label != nil { withLabel += 1 }
        if photo.flag == .reject { rejected += 1 }
    }
    print("""
        photos: \(library.photoCount), with keywords: \(withKeywords), with a label: \(withLabel), rejected: \(rejected)
        with stars, which aren't taken over: \(withStars)
        keywords: \(library.keywords.count), synonyms: \(library.keywords.reduce(0) { $0 + $1.synonymCount })
        own label names: \(library.labelNames.count), folders with a label: \(library.labeledFolders.count)
        collections: \(library.albums.count { !$0.isFolder }), smart ones among them: \(library.albums.count { $0.rules != nil }), \
        folders: \(library.albums.count(where: \.isFolder))
        changes that were only in the log: \(library.changesInLog)
        damaged logs beside the library: \(library.damagedLogs.count)
        copies from before an upgrade, which weren't read: \(library.keptCopies)
        read twice in \(ContinuousClock.now - start)
        """)
} catch {
    print("The library wasn't read, and nothing was changed. \(explanation(of: error))")
    exit(1)
}
