import ChidoriDomain

/// Refuses a filter of a smart album with something that LightCraft didn't have when this program
/// was written. Otherwise the album would later get rules that find other photos.
///
/// Which of these chidori has something for is another question, which only concerns that album.
func checkFilter(_ reader: inout JSONReader, _ format: CatalogFormat) throws {
    try reader.members(format.filter) { reader, key in
        switch key {
        case "flag": try checkValues(&reader, of: "flag", LightCraftPhoto.Flag.self, isList: false)
        case "flags": try checkValues(&reader, of: "flags", LightCraftPhoto.Flag.self, isList: true)
        case "label": try checkValues(&reader, of: "label", Label.self, isList: false)
        case "labels": try checkValues(&reader, of: "labels", Label.self, isList: true)
        case "ruleSet": if try !reader.null() { try checkRuleSet(&reader, format) }
        default: try reader.skipValue()
        }
    }
}

private func checkValues<Value: RawRepresentable<String>>(
    _ reader: inout JSONReader, of field: String, _: Value.Type, isList: Bool
) throws {
    func check(_ reader: inout JSONReader) throws {
        let _: Value = try knownValue(reader.string(), of: field)
    }
    if try reader.null() { return }
    if isList { try reader.elements(check) } else { try check(&reader) }
}

/// `{"match":"all","rules":[…]}`. The depth is limited, because `JSONReader` refuses to skip
/// anything deeper, and all of the snapshot was skipped once before.
private func checkRuleSet(_ reader: inout JSONReader, _ format: CatalogFormat) throws {
    try reader.members(.ruleSet) { reader, key in
        switch key {
        case "match":
            let match = try reader.string()
            guard ["all", "any", "none"].contains(match) else { throw LibraryRefusal.unknownValue(field: "match", match) }
        default:
            try reader.elements { reader in try checkRule(&reader, format) }
        }
    }
}

/// Either a group, or a field with an operator and a value.
private func checkRule(_ reader: inout JSONReader, _ format: CatalogFormat) throws {
    var ahead = reader
    var isGroup = false
    try ahead.members { ahead, key in
        if case "group" = key { isGroup = true }
        try ahead.skipValue()
    }
    if isGroup {
        return try reader.members(.ruleGroup) { reader, _ in try checkRuleSet(&reader, format) }
    }
    try reader.members(.rule) { reader, key in
        guard case "field" = key else { return try reader.skipValue() }
        let field = try reader.string()
        guard format.ruleFields.contains(field) else { throw LibraryRefusal.unknownValue(field: "field", field) }
    }
}
