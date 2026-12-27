import ChidoriDomain

/// A folder that LightCraft has a color label for. It needn't have photos.
public struct LightCraftFolder: Equatable, Sendable {
    /// From the start of the Mac's disk, like a photo's path.
    public let path: String
    public let label: Label
}

/// What LightCraft keeps about folders, by their paths. Those that were only made with LightCraft,
/// and have no label, are left out.
func readFolderLabels(_ snapshot: Snapshot) throws -> [ExactText: Label] {
    var labels: [ExactText: Label] = [:]
    var known: Set<ExactText> = []
    try snapshot.readPart("folder_records") { reader in
        try reader.members { reader, key in
            let path = ExactText(text: folderKey(try key.text()))
            guard known.insert(path).inserted else { throw LibraryRefusal.repeatedKey(file: reader.file, key.source) }
            labels[path] = try readFolderLabel(&reader)
        }
    }
    return labels
}

func readFolderLabel(_ reader: inout JSONReader) throws -> Label? {
    var label: Label?
    try reader.members(.folderRecord) { reader, key in
        guard case "label" = key else { return try reader.skipValue() }
        label = try reader.null() ? nil : knownValue(reader.string(), of: "label")
    }
    return label
}

/// To LightCraft, both slashes separate names. Scalars instead of characters, because a slash with an accent after
/// it is another `Character`.
func withSlashes(_ path: String) -> String {
    guard path.utf8.contains(UInt8(ascii: "\\")) else { return path }
    return String(String.UnicodeScalarView(path.unicodeScalars.map { $0 == "\\" ? "/" : $0 }))
}

/// How LightCraft tells on a Mac whether two paths name the same folder: `folder_key` in its
/// `query.rs`. The snapshot has them like this already, but the log has them as they were typed.
func folderKey(_ path: String) -> String {
    let path = withSlashes(path)
    var names: [Substring.UnicodeScalarView] = []
    for name in path.unicodeScalars.split(separator: "/") {
        switch String(name) {
        case ".": break
        case "..": _ = names.popLast()
        default: names.append(name)
        }
    }
    // Two slashes at the start are a server's name, which is on no volume of the Mac.
    let start = path.utf8.starts(with: "//".utf8) ? "//" : "/"
    return start + names.map { String($0) }.joined(separator: "/")
}
