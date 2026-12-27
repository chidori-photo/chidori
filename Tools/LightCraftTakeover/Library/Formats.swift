/// The one format of LightCraft's catalog that this program reads (#470): 15, with the photos in
/// segments, as commit c425fc976a writes it. That is the maintainer's own build. Other builds used
/// the same number for something else, so everything here is compared with that commit's `journal.rs`,
/// `segments.rs`, `stored.rs`, `model.rs`, `keywords.rs`, `query.rs` and `rules.rs`.
enum CatalogFormat {
    static let version: UInt32 = 15
    /// LightCraft writes a segment anew only if one of its photos changed. So those from before the
    /// maintainer's last upgrade still have the number that his builds until 7248a97a77 used for
    /// segments. Their photos have the same members, or fewer.
    static let segmentVersions: Set<UInt32> = [version, 11]

    /// `FIELDS` in `rules.rs`: what a rule can ask for.
    static let ruleFields: Set = [
        "rating", "flag", "label", "text",
        "album", "virtualCopy", "copyName", "stacked",
        "fileName", "extension", "filePath", "kind", "format", "duration", "sameContent", "truncated",
        "captureDate", "importDate", "editDate",
        "keywords", "keywordCount", "person", "personCount",
        "title", "caption", "altText", "creator", "copyright", "copyrightStatus",
        "camera", "lens", "focalLength", "aperture", "shutterSpeed", "iso", "flash", "exposureBias", "cameraSerial",
        "location", "city", "state", "country", "hasGps",
        "longEdge", "shortEdge", "aspect", "megapixels",
        "edited", "cropped", "treatment",
        "sharpness", "bestOfGroup",
    ]
}

extension MemberNames {
    // MARK: - The files

    /// `defaults` is what the photos' edits leave out, which the takeover doesn't need: the defaults
    /// of everything else are fixed. `photos` is only their number.
    static let snapshot = MemberNames(always: ["format", "version", "seq", "defaults", "catalog", "segments", "photos"])
    static let catalog = MemberNames(
        always: ["photos", "albums", "next_photo", "next_album", "next_stack"],
        sometimes: ["stacks", "label_names", "browsed", "keyword_list", "folder_records", "grids"])
    static let segment = MemberNames(always: ["name", "first", "photos", "bytes", "crc"])
    static let segmentFile = MemberNames(always: ["format", "version", "photos"])
    static let logLine = MemberNames(always: ["seq", "crc", "op"])

    // MARK: - The catalog

    /// `StoredPhoto` in `stored.rs`. What a photo doesn't have is left out.
    static let photo = MemberNames(
        always: ["id", "source", "file_name", "format", "width", "height", "imported", "develop"],
        sometimes: [
            "kind", "file_size", "captured", "meta", "rating", "flag", "label", "edited", "versions", "history",
            "history_cursor", "deleted", "local", "duration", "as_shot_wb", "content_hash", "embedded_lens", "left_in_file",
            "copy_of", "copy_name", "import_look", "analysis", "preview_only", "preview_checked", "truncated", "local_baseline",
        ])
    /// `StoredMeta` in `stored.rs`.
    static let metadata = MemberNames(always: [], sometimes: [
        "camera", "make", "lens", "lens_make", "focal_mm", "aperture", "shutter", "iso", "flash", "exposure_bias",
        "serial_number", "location", "city", "state", "country", "gps", "title", "caption", "alt_text",
        "extended_description", "copyright", "copyright_status", "usage_terms", "copyright_url", "creator", "keywords",
        "regions", "focus",
    ])
    /// `scene` is for LightCraft's own demo pictures, which have no `path`.
    static let source = MemberNames(always: ["type"], sometimes: ["path", "scene"])

    static let album = MemberNames(
        always: ["id", "name", "parent", "folder", "photos", "cover"], sometimes: ["smart", "quick", "order"])
    static let stack = MemberNames(always: ["id", "photos", "collapsed"])

    /// `Filter` in `query.rs`: a smart album.
    static let filter = MemberNames(
        always: [
            "text", "rating", "ratingOp", "flag", "label", "kind", "edited", "album", "deleted", "date", "libraryFolder",
            "keyword", "person", "camera", "lens", "dateFrom", "dateTo", "imported", "importedFrom", "merged", "folder",
            "subfolders",
        ],
        sometimes: ["only", "onlyNone", "labels", "flags", "albums", "dates", "libraryFolders", "keywords", "ruleSet"])
    static let ruleSet = MemberNames(always: ["match", "rules"])
    static let rule = MemberNames(always: ["field", "op", "value"])
    /// Rules inside of others.
    static let ruleGroup = MemberNames(always: ["group"])

    /// `FolderRecord` in `folders.rs`.
    static let folderRecord = MemberNames(always: [], sometimes: ["label", "made"])

    static let listedKeyword = MemberNames(always: ["path", "info"])
    static let keywordInfo = MemberNames(
        always: ["includeOnExport", "exportContaining", "exportSynonyms", "person"],
        sometimes: ["synonyms", "newKeywordsInside", "keywordShortcut"])

    // MARK: - The changes in the log

    /// `Op` in `lib.rs`: what each kind of change has besides its name.
    static let changes: [String: MemberNames] = [
        "addPhoto": change(["photo"]), "removePhoto": change(["id"]),
        "setRating": change(["id", "rating"]), "setFlag": change(["id", "flag"]), "setLabel": change(["id", "label"]),
        "setDevelop": change(["id", "settings", "label", "edited"]), "setMeta": change(["id", "meta"]),
        "setDeleted": change(["id", "deleted"]), "setLocal": change(["id", "local"]),
        "setVersions": change(["id", "versions"]), "setHistory": change(["id", "history"]),
        "pushHistory": change(["id", "step"]), "setHistoryCursor": change(["id", "cursor"]),
        "setCaptured": change(["id", "captured"]), "setAnalysis": change(["id", "analysis"]),
        "setFile": change(["id", "file_name", "source"]),
        "relink": change(["id", "file_name", "source"], sometimes: ["format"]),
        "setContent": change(
            ["id", "width", "height", "file_size", "content_hash"], sometimes: ["preview_only", "preview_checked", "truncated"]),
        "setEmbeddedLens": change(["id", "lens"]), "setAsShotWb": change(["id", "wb"]),
        "addAlbum": change(["album"]), "removeAlbum": change(["id"]), "renameAlbum": change(["id", "name"]),
        "moveAlbum": change(["id", "parent"]), "setAlbumOrder": change(["id", "order"]),
        "setAlbumPhotos": change(["id", "photos"]), "setAlbumCover": change(["id", "cover"]),
        "setAlbumRules": change(["id", "rules"]),
        "addStack": change(["stack"]), "removeStack": change(["id"]), "setStack": change(["id", "photos", "collapsed"]),
        "setLabelName": change(["label", "name"]), "setKeyword": change(["path", "info"]),
        "setBrowsed": change(["folder", "at"]), "setFolderRecord": change(["folder", "record"]),
        "batch": change(["ops"]),
    ]

    private static func change(_ always: [StaticString], sometimes: [StaticString] = []) -> MemberNames {
        MemberNames(always: ["op"] + always, sometimes: sometimes)
    }
}
