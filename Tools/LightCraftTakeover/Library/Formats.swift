/// A format of LightCraft's catalog that somebody has compared with this reader (#470).
///
/// LightCraft counts its versions up, but its branches used the same numbers for different
/// things, so a number alone says nothing. Before adding one, read what it changed in
/// LightCraft's `journal.rs`, `model.rs`, `keywords.rs`, `query.rs` and `rules.rs`.
struct CatalogFormat: Sendable {
    let version: UInt32
    let layout: SnapshotLayout
    let photo: MemberNames
    let metadata: MemberNames
    let album: MemberNames
    /// The filter of a smart album.
    let filter: MemberNames
    /// What a rule can ask for.
    let ruleFields: Set<String>

    static let all = [version33, version18]

    /// By LightCraft's `main` at bb7317f9. It writes most fields even if they are empty.
    private static let version33 = CatalogFormat(
        version: 33,
        layout: .oneFile,
        photo: MemberNames(
            always: [
                "id", "source", "file_name", "kind", "format", "width", "height", "file_size", "captured", "imported",
                "meta", "rating", "flag", "label", "develop", "edited", "versions", "history", "deleted", "duration",
                "as_shot_wb",
            ],
            sometimes: [
                "history_cursor", "local", "source_relative_wb", "content_hash", "dng_origin", "embedded_lens",
                "lens_checked", "proraw_local_tone", "copy_of", "copy_name", "import_look", "sidecar_read_profile",
                "analysis", "preview_only", "preview_checked", "sensor_promoted", "local_baseline",
            ]),
        metadata: MemberNames(
            always: [
                "camera", "lens", "focal_mm", "aperture", "shutter", "iso", "location", "city", "state", "country",
                "gps", "title", "caption", "alt_text", "extended_description", "copyright", "creator", "keywords",
            ],
            sometimes: [
                "make", "lens_make", "exposure_time", "flash", "exposure_bias", "serial_number", "country_code",
                "copyright_status", "usage_terms", "copyright_url", "film_stock", "film_camera", "film_lens", "regions",
                "focus", "fuji_recipe", "fuji_recipe_known", "fuji_recipe_recheck",
            ]),
        album: MemberNames(always: albumAlways, sometimes: ["smart", "quick", "order", "photo_order"]),
        filter: MemberNames(
            always: filterAlways + ["filmStock", "filmCamera", "filmLens"],
            sometimes: filterSometimes + ["jpegOnly", "missing"]),
        ruleFields: ruleFields.union(["missing", "filmStock", "filmCamera", "filmLens"]))

    /// By pull request 2983 at 02715017. It leaves out what a photo doesn't have.
    private static let version18 = CatalogFormat(
        version: 18,
        layout: .segments,
        photo: MemberNames(
            always: ["id", "source", "file_name", "format", "width", "height", "imported", "develop"],
            sometimes: [
                "kind", "file_size", "captured", "meta", "rating", "flag", "label", "edited", "versions", "history",
                "history_cursor", "deleted", "local", "duration", "as_shot_wb", "content_hash", "embedded_lens",
                "copy_of", "copy_name", "import_look", "analysis", "preview_only", "preview_checked", "local_baseline",
                "lens_checked", "proraw_local_tone",
            ]),
        metadata: MemberNames(
            always: [],
            sometimes: [
                "camera", "make", "lens", "lens_make", "focal_mm", "aperture", "shutter", "exposure_time", "iso",
                "flash", "exposure_bias", "serial_number", "location", "city", "state", "country", "gps", "title",
                "caption", "alt_text", "extended_description", "copyright", "copyright_status", "usage_terms",
                "copyright_url", "creator", "keywords", "regions", "focus",
            ]),
        album: MemberNames(always: albumAlways, sometimes: ["smart", "quick", "order"]),
        filter: MemberNames(always: filterAlways, sometimes: filterSometimes),
        ruleFields: ruleFields)

    // MARK: - The same in both

    private static let albumAlways: [StaticString] = ["id", "name", "parent", "folder", "photos", "cover"]

    /// `Filter` in `query.rs`.
    private static let filterAlways: [StaticString] = [
        "text", "rating", "ratingOp", "flag", "label", "kind", "edited", "album", "deleted", "date", "libraryFolder",
        "keyword", "person", "camera", "lens", "dateFrom", "dateTo", "imported", "importedFrom", "merged", "folder",
        "subfolders",
    ]
    private static let filterSometimes: [StaticString] = [
        "only", "onlyNone", "labels", "unlabeled", "flags", "virtualCopy", "ruleSet",
    ]

    /// `FIELDS` in `rules.rs`.
    private static let ruleFields: Set = [
        "rating", "flag", "label", "text",
        "album", "virtualCopy", "copyName", "stacked",
        "fileName", "extension", "filePath", "kind", "format", "duration", "sameContent",
        "captureDate", "importDate", "editDate",
        "keywords", "keywordCount", "person", "personCount",
        "title", "caption", "altText", "creator", "copyright", "copyrightStatus",
        "camera", "lens", "focalLength", "aperture", "shutterSpeed", "iso", "flash", "exposureBias", "cameraSerial",
        "location", "city", "state", "country", "hasGps", "gpsArea", "gpsRadius",
        "longEdge", "shortEdge", "aspect", "megapixels",
        "edited", "cropped", "treatment",
        "sharpness", "bestOfGroup",
    ]
}

extension MemberNames {
    /// `scene` is for LightCraft's own demo pictures, which have no `path`.
    static let source = MemberNames(always: ["type"], sometimes: ["path", "scene"])

    static let ruleSet = MemberNames(always: ["match", "rules"])
    static let rule = MemberNames(always: ["field", "op", "value"])
    /// Rules inside of others.
    static let ruleGroup = MemberNames(always: ["group"])

    static let listedKeyword = MemberNames(always: ["path", "info"])
    static let keywordInfo = MemberNames(
        always: ["includeOnExport", "exportContaining", "exportSynonyms", "person"],
        sometimes: ["synonyms", "newKeywordsInside", "keywordShortcut"])

    static let segment = MemberNames(always: ["name", "first", "photos", "bytes", "crc"])
    static let logLine = MemberNames(always: ["seq", "crc", "op"])
    /// What each kind of change in the log has. None is known yet.
    static let changes: [String: MemberNames] = [:]
}
