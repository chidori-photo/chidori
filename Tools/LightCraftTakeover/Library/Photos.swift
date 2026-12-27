import ChidoriDomain

/// Reads one photo. What a photo doesn't have is `null` or empty in version 33, and left out in 18.
///
/// Most of a photo's bytes are its edits, which are skipped.
func readPhoto(_ reader: inout JSONReader, id: UInt64, _ format: CatalogFormat) throws -> LightCraftPhoto {
    var ownID: UInt64 = 0
    var path: String?
    var fileSize: UInt64 = 0
    var width: UInt32 = 0
    var height: UInt32 = 0
    var captured: String?
    var keywords: [[String]] = []
    var rating: UInt8 = 0
    var label: Label?
    var flag = LightCraftPhoto.Flag.none
    var isDeleted = false
    var isBrowsed = false
    var copyOf: UInt64?
    try reader.members(format.photo) { reader, key in
        switch key {
        case "id": ownID = try reader.integer()
        case "source": path = try readPath(&reader)
        case "file_size": fileSize = try reader.integer()
        case "width": width = try reader.integer()
        case "height": height = try reader.integer()
        case "captured": captured = try reader.null() ? nil : reader.string()
        case "meta":
            try reader.members(format.metadata) { reader, key in
                guard case "keywords" = key else { return try reader.skipValue() }
                try reader.elements { reader in
                    let levels = keywordLevels(try reader.string())
                    if !levels.isEmpty { keywords.append(levels) }
                }
            }
        case "rating": rating = try reader.integer()
        case "label": label = try reader.null() ? nil : knownValue(reader.string(), of: "label")
        case "flag": flag = try knownValue(reader.string(), of: "flag")
        case "deleted": isDeleted = try reader.bool()
        case "local": isBrowsed = try reader.bool()
        case "copy_of": copyOf = try reader.null() ? nil : reader.integer()
        default: try reader.skipValue()
        }
    }
    guard ownID == id else { throw LibraryRefusal.wrongID(.photo, id) }
    return LightCraftPhoto(
        id: id, path: path, fileSize: fileSize, width: width, height: height, captured: captured,
        keywords: keywords, rating: rating, label: label, flag: flag, isDeleted: isDeleted, isBrowsed: isBrowsed, copyOf: copyOf)
}

/// `{"type":"file","path":"…"}`, or `{"type":"demo","scene":3}` for a picture that LightCraft
/// draws itself.
private func readPath(_ reader: inout JSONReader) throws -> String? {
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
