/// What the catalog alone has: the labels and their names, ratings, keywords and smart collections.
public enum OwnWork {
    /// SQL that reads all of it.
    public static let queries = [
        "SELECT id, color_label, rating FROM media_items ORDER BY id",
        "SELECT id, color_label FROM folders ORDER BY id",
        "SELECT id, parent_id, name FROM keywords ORDER BY id",
        "SELECT item_id, keyword_id FROM media_item_keywords ORDER BY item_id, keyword_id",
        "SELECT id, parent_id, name FROM collection_folders ORDER BY id",
        "SELECT id, folder_id, name, rules FROM smart_collections ORDER BY id",
        "SELECT label, name FROM label_names ORDER BY label",
    ]
}
