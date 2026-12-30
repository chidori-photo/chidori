import Foundation

// Two looks at how chidori reads originals (#1004), with made-up files in a folder that the
// caller names, which is best on the NAS. It writes only into a new folder there, and removes it
// at the end. Nothing else in the named folder is read or changed.
//
//   OriginalReads status-time FOLDER [COMMAND]   which kinds of access change the status time
//   OriginalReads measure FOLDER [COPIES [PHOTO]]   bytes and time per photo, before and after;
//                                                with a name such as photo.jpg, only of that one

setvbuf(stdout, nil, _IOLBF, 0)
let arguments = Array(CommandLine.arguments.dropFirst())
guard arguments.count >= 2, arguments.count <= (arguments[0] == "measure" ? 4 : 3), ["status-time", "measure"].contains(arguments[0]) else {
    print("usage: OriginalReads status-time FOLDER [COMMAND] | measure FOLDER [COPIES [PHOTO]]")
    exit(2)
}
var isDirectory: ObjCBool = false
guard FileManager.default.fileExists(atPath: arguments[1], isDirectory: &isDirectory), isDirectory.boolValue else {
    print("There is no such folder.")
    exit(2)
}
let run = "chidori-reads-\(UUID().uuidString.prefix(8))"
let folder = URL(filePath: arguments[1], directoryHint: .isDirectory).appending(path: run, directoryHint: .isDirectory)
do {
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: folder) }
    if arguments[0] == "measure" {
        try await Measurement(
            folder: folder, copies: arguments.dropFirst(2).first.flatMap { Int($0) } ?? 64,
            photo: arguments.dropFirst(3).first
        ).run()
    } else {
        let result = try StatusTimeCheck(folder: folder, look: arguments.dropFirst(2).first).run()
        try? FileManager.default.removeItem(at: folder)
        exit(result.rawValue)
    }
}
