import ChidoriDomain

/// Reads one photo. What it doesn't have is left out, and then it is 0, none, empty or false.
///
/// Most of a photo's bytes are its edits, which are skipped.
func readPhoto(_ reader: inout JSONReader) throws -> LightCraftPhoto {
    var id: UInt64 = 0
    var path: String?
    var fileSize: UInt64 = 0
    var width: UInt32 = 0
    var height: UInt32 = 0
    var captured: String?
    var keywords: [[String]] = []
    var storedKeywords: [String] = []
    var rating: UInt8 = 0
    var label: Label?
    var flag = LightCraftPhoto.Flag.none
    var isDeleted = false
    var isBrowsed = false
    var copyOf: UInt64?
    var imported: Int64?
    try reader.members(.photo) { reader, key in
        switch key {
        case "id": id = try reader.integer()
        case "source": path = try readPath(&reader)
        case "file_size": fileSize = try reader.integer()
        case "width": width = try reader.integer()
        case "height": height = try reader.integer()
        case "captured": captured = try reader.null() ? nil : reader.string()
        case "meta":
            storedKeywords = try readKeywords(&reader)
            keywords = keywordsByLevels(storedKeywords)
        case "rating": rating = try reader.integer()
        case "label": label = try reader.null() ? nil : knownValue(reader.string(), of: "label")
        case "flag": flag = try knownValue(reader.string(), of: "flag")
        case "deleted": isDeleted = try reader.bool()
        case "local": isBrowsed = try reader.bool()
        case "copy_of": copyOf = try reader.null() ? nil : reader.integer()
        // LightCraft's clock is in UTC (`system_clock` in its `commit.rs`).
        case "imported": imported = secondsOfCapture(try reader.string())
        default: try reader.skipValue()
        }
    }
    return LightCraftPhoto(
        id: id, path: path, fileSize: fileSize, width: width, height: height, captured: captured,
        keywords: keywords, storedKeywords: storedKeywords, rating: rating, label: label, flag: flag, isDeleted: isDeleted,
        isBrowsed: isBrowsed, copyOf: copyOf, imported: imported)
}

/// The keywords in a photo's metadata as they are stored, or none if it leaves them out.
func readKeywords(_ reader: inout JSONReader) throws -> [String] {
    var keywords: [String] = []
    try reader.members(.metadata) { reader, key in
        guard case "keywords" = key else { return try reader.skipValue() }
        try reader.elements { reader in keywords.append(try reader.string()) }
    }
    return keywords
}

func keywordsByLevels(_ stored: [String]) -> [[String]] { stored.map(keywordLevels).filter { !$0.isEmpty } }

/// `{"type":"file","path":"…"}`, or `{"type":"demo","scene":3}` for a picture that LightCraft
/// draws itself.
func readPath(_ reader: inout JSONReader) throws -> String? {
    var type = ""
    var path: String?
    var hasScene = false
    try reader.members(.source) { reader, key in
        switch key {
        case "type": type = try reader.string()
        case "path": path = try reader.string()
        default:
            try reader.skipValue()
            hasScene = true
        }
    }
    switch (type, path, hasScene) {
    case ("file", let path?, false): return path
    case ("demo", nil, true): return nil
    case ("file", _, _), ("demo", _, _): throw reader.unreadable
    default: throw LibraryRefusal.unknownValue(field: "source", type)
    }
}

/// A value of a fixed set, or a refusal if LightCraft has one that this program doesn't know.
func knownValue<Value: RawRepresentable<String>>(_ text: String, of field: String) throws -> Value {
    guard let value = Value(rawValue: text) else { throw LibraryRefusal.unknownValue(field: field, text) }
    return value
}
