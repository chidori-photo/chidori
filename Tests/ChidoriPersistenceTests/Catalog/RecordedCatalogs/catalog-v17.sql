CREATE TABLE grdb_migrations (identifier TEXT NOT NULL PRIMARY KEY);

CREATE TABLE volumes (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    identity_key TEXT NOT NULL COLLATE NOCASE UNIQUE
        CHECK (length(identity_key) > 0),
    kind TEXT NOT NULL CHECK (kind IN ('network', 'local')),
    last_rescan_at INTEGER, last_full_rescan_at INTEGER,
    CHECK (
        (kind = 'network' AND instr(identity_key, '/') > 0)
        OR (kind = 'local' AND instr(identity_key, '/') = 0)
    )
) STRICT;

CREATE TABLE folders (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    volume_id INTEGER NOT NULL REFERENCES volumes(id) ON DELETE RESTRICT,
    parent_id INTEGER,
    display_name TEXT NOT NULL CHECK (length(display_name) > 0),
    display_path TEXT NOT NULL,
    canonical_key TEXT NOT NULL,
    other_name TEXT CHECK (other_name IS NULL OR length(other_name) > 0),
    index_state TEXT NOT NULL DEFAULT 'notIndexed'
        CHECK (index_state IN ('notIndexed', 'indexing', 'indexed', 'stale')),
    last_checked_at INTEGER,
    failure TEXT CHECK (
        failure IS NULL
        OR (failure IN ('permissionDenied', 'unreadable', 'timedOut')
            AND index_state IN ('notIndexed', 'stale'))
    ),
    is_missing INTEGER NOT NULL DEFAULT 0 CHECK (
        is_missing = 0
        OR (is_missing = 1
            AND parent_id IS NOT NULL
            AND index_state IN ('notIndexed', 'stale'))
    ),
    subfolders_known INTEGER NOT NULL DEFAULT 0 CHECK (subfolders_known IN (0, 1)),
    is_chosen INTEGER NOT NULL DEFAULT 0 CHECK (is_chosen IN (0, 1)),
    color_label TEXT CHECK (
    color_label IS NULL
    OR color_label IN ('red', 'yellow', 'green', 'blue', 'purple')
), listed_modified_at INTEGER
    CHECK (listed_modified_at IS NULL OR index_state = 'indexed'),
    UNIQUE (volume_id, canonical_key),
    UNIQUE (id, volume_id),
    CHECK ((parent_id IS NULL AND id = 1) OR (parent_id IS NOT NULL AND id <> 1)),
    FOREIGN KEY (parent_id, volume_id)
        REFERENCES folders(id, volume_id) ON DELETE RESTRICT
) STRICT;

CREATE UNIQUE INDEX idx_folders_single_root
ON folders((1)) WHERE parent_id IS NULL;

CREATE INDEX idx_folders_parent ON folders(parent_id);

CREATE INDEX idx_folders_chosen
ON folders (index_state, last_checked_at) WHERE is_chosen = 1 AND is_missing = 0;

CREATE TRIGGER prevent_root_folder_delete
BEFORE DELETE ON folders
WHEN OLD.parent_id IS NULL
BEGIN
    SELECT RAISE(ABORT, 'root folder cannot be deleted');
END;

CREATE TABLE media_items (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    folder_id INTEGER NOT NULL REFERENCES folders(id) ON DELETE RESTRICT,
    kind TEXT NOT NULL CHECK (kind IN ('photo', 'video', 'unsupported')),
    display_name TEXT NOT NULL CHECK (length(display_name) > 0),
    canonical_name TEXT NOT NULL CHECK (length(canonical_name) > 0),
    other_name TEXT CHECK (other_name IS NULL OR length(other_name) > 0),
    capture_date INTEGER,
    width INTEGER CHECK (width IS NULL OR width >= 0),
    height INTEGER CHECK (height IS NULL OR height >= 0),
    orientation INTEGER CHECK (orientation IS NULL OR orientation BETWEEN 1 AND 8),
    duration_ms INTEGER CHECK (duration_ms IS NULL OR duration_ms >= 0),
    codec TEXT,
    file_size INTEGER NOT NULL CHECK (file_size >= 0),
    modified_at INTEGER NOT NULL,
    date_added INTEGER NOT NULL,
    quick_hash BLOB CHECK (quick_hash IS NULL OR length(quick_hash) = 32),
    is_missing INTEGER NOT NULL DEFAULT 0 CHECK (is_missing IN (0, 1)),
    is_provisional INTEGER NOT NULL DEFAULT 0 CHECK (is_provisional IN (0, 1)),
    color_label TEXT CHECK (
    color_label IS NULL
    OR color_label IN ('red', 'yellow', 'green', 'blue', 'purple')
), missing_since INTEGER
    CHECK (missing_since IS NULL OR is_missing = 1), rating INTEGER NOT NULL DEFAULT 0
    CHECK (rating BETWEEN -1 AND 5),
    CHECK (kind <> 'photo' OR (duration_ms IS NULL AND codec IS NULL)),
    CHECK (kind <> 'video' OR orientation IS NULL),
    CHECK (kind <> 'unsupported' OR (
        capture_date IS NULL AND width IS NULL AND height IS NULL
        AND orientation IS NULL AND duration_ms IS NULL AND codec IS NULL
    ))
) STRICT;

CREATE INDEX idx_media_items_folder_name
ON media_items (folder_id, canonical_name);

CREATE INDEX idx_media_items_folder_capture_date
ON media_items (folder_id, capture_date DESC, canonical_name);

CREATE INDEX idx_media_items_folder_date_added
ON media_items (folder_id, date_added DESC, canonical_name);

CREATE UNIQUE INDEX idx_media_items_present_name
ON media_items (folder_id, canonical_name) WHERE is_missing = 0;

CREATE INDEX idx_media_items_other_name
ON media_items (folder_id) WHERE other_name IS NOT NULL;

CREATE INDEX idx_media_items_file_size
ON media_items (file_size);

CREATE TABLE index_jobs (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    scope_kind TEXT NOT NULL CHECK (scope_kind IN ('everything', 'folders')),
    status TEXT NOT NULL
        CHECK (status IN ('queued', 'running', 'interrupted', 'completed')),
    is_automatic INTEGER NOT NULL DEFAULT 0 CHECK (
        is_automatic = 0 OR (is_automatic = 1 AND scope_kind = 'folders')
    )
) STRICT;

CREATE UNIQUE INDEX idx_index_jobs_single_active
ON index_jobs((1)) WHERE status IN ('queued', 'running', 'interrupted');

CREATE TABLE index_job_folders (
    job_id INTEGER NOT NULL REFERENCES index_jobs(id) ON DELETE CASCADE,
    folder_id INTEGER NOT NULL REFERENCES folders(id) ON DELETE RESTRICT,
    PRIMARY KEY (job_id, folder_id)
) STRICT;

CREATE INDEX idx_index_job_folders_folder
ON index_job_folders (folder_id);

CREATE TABLE keywords (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    parent_id INTEGER REFERENCES keywords(id) ON DELETE RESTRICT,
    name TEXT NOT NULL CHECK (length(name) > 0),
    canonical_name TEXT NOT NULL CHECK (length(canonical_name) > 0),
    CHECK (parent_id IS NULL OR parent_id <> id)
) STRICT;

CREATE UNIQUE INDEX idx_keywords_nested_name
    ON keywords (parent_id, canonical_name) WHERE parent_id IS NOT NULL;

CREATE UNIQUE INDEX idx_keywords_top_level_name
    ON keywords (canonical_name) WHERE parent_id IS NULL;

CREATE TRIGGER prevent_keyword_cycle
BEFORE UPDATE OF parent_id ON keywords
WHEN NEW.parent_id IS NOT NULL
BEGIN
    SELECT RAISE(ABORT, 'a keyword cannot be inside itself')
    WHERE NEW.id IN (
        WITH RECURSIVE above(id) AS (
            SELECT NEW.parent_id
            UNION
            SELECT keywords.parent_id FROM above JOIN keywords ON keywords.id = above.id
            WHERE keywords.parent_id IS NOT NULL
        )
        SELECT id FROM above
    );
END;

CREATE TABLE media_item_keywords (
    item_id INTEGER NOT NULL REFERENCES media_items(id) ON DELETE RESTRICT,
    keyword_id INTEGER NOT NULL REFERENCES keywords(id) ON DELETE RESTRICT,
    PRIMARY KEY (item_id, keyword_id)
) STRICT, WITHOUT ROWID;

CREATE INDEX idx_media_item_keywords_keyword
    ON media_item_keywords (keyword_id, item_id);

CREATE TABLE smart_collections (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    name TEXT NOT NULL CHECK (length(name) > 0),
    rules TEXT NOT NULL CHECK (json_valid(rules))
, folder_id INTEGER REFERENCES collection_folders(id) ON DELETE RESTRICT, canonical_name TEXT CHECK (canonical_name IS NULL OR length(canonical_name) > 0)) STRICT;

CREATE TABLE smart_collection_uses (
    collection_id INTEGER NOT NULL REFERENCES smart_collections(id) ON DELETE CASCADE,
    used_id INTEGER NOT NULL REFERENCES smart_collections(id) ON DELETE RESTRICT,
    PRIMARY KEY (collection_id, used_id)
) STRICT, WITHOUT ROWID;

CREATE INDEX idx_smart_collection_uses_used
    ON smart_collection_uses (used_id, collection_id);

CREATE TRIGGER add_smart_collection_uses
AFTER INSERT ON smart_collections
BEGIN
    INSERT INTO smart_collection_uses (collection_id, used_id)
    SELECT DISTINCT NEW.id, iif(type = 'integer', atom, NULL)
    FROM json_tree(NEW.rules) WHERE key = 'collection';
END;

CREATE TRIGGER change_smart_collection_uses
AFTER UPDATE OF rules ON smart_collections
BEGIN
    DELETE FROM smart_collection_uses
    WHERE collection_id = NEW.id
        AND used_id NOT IN (SELECT atom FROM json_tree(NEW.rules) WHERE key = 'collection');
    INSERT INTO smart_collection_uses (collection_id, used_id)
    SELECT DISTINCT NEW.id, iif(type = 'integer', atom, NULL)
    FROM json_tree(NEW.rules)
    WHERE key = 'collection' AND NOT EXISTS (
        SELECT 1 FROM smart_collection_uses
        WHERE collection_id = NEW.id AND used_id = iif(type = 'integer', atom, NULL)
    );
END;

CREATE TRIGGER check_new_smart_collection_use
BEFORE INSERT ON smart_collection_uses
BEGIN
    SELECT RAISE(ABORT, 'a smart collection cannot use itself')
    WHERE NEW.collection_id IN (
        WITH RECURSIVE used(id) AS (
            SELECT NEW.used_id
            UNION
            SELECT uses.used_id FROM used
            JOIN smart_collection_uses AS uses ON uses.collection_id = used.id
        )
        SELECT id FROM used
    );
    SELECT RAISE(ABORT, 'change the rules instead')
    WHERE NOT EXISTS (
        SELECT 1 FROM smart_collections AS collections, json_tree(collections.rules) AS rules
        WHERE collections.id = NEW.collection_id AND rules.key = 'collection' AND rules.atom = NEW.used_id
    );
END;

CREATE TRIGGER prevent_smart_collection_uses_update
BEFORE UPDATE ON smart_collection_uses
BEGIN
    SELECT RAISE(ABORT, 'change the rules instead');
END;

CREATE TRIGGER prevent_smart_collection_uses_delete
BEFORE DELETE ON smart_collection_uses
WHEN EXISTS (
    SELECT 1 FROM smart_collections AS collections, json_tree(collections.rules) AS rules
    WHERE collections.id = OLD.collection_id AND rules.key = 'collection' AND rules.atom = OLD.used_id
)
BEGIN
    SELECT RAISE(ABORT, 'change the rules instead');
END;

CREATE INDEX idx_media_items_to_match
    ON media_items (file_size, quick_hash)
    WHERE is_provisional = 1 AND is_missing = 0 AND quick_hash IS NOT NULL;

CREATE TABLE collection_folders (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    parent_id INTEGER REFERENCES collection_folders(id) ON DELETE RESTRICT,
    name TEXT NOT NULL CHECK (length(name) > 0),
    canonical_name TEXT NOT NULL CHECK (length(canonical_name) > 0),
    CHECK (parent_id IS NULL OR parent_id <> id)
) STRICT;

CREATE UNIQUE INDEX idx_collection_folders_name
    ON collection_folders (ifnull(parent_id, 0), canonical_name);

CREATE UNIQUE INDEX idx_smart_collections_name
    ON smart_collections (ifnull(folder_id, 0), canonical_name);

CREATE TRIGGER prevent_collection_folder_loop
BEFORE UPDATE OF parent_id ON collection_folders
WHEN NEW.parent_id IS NOT NULL
BEGIN
    SELECT RAISE(ABORT, 'a collection folder cannot be inside itself')
    WHERE NEW.id IN (
        WITH RECURSIVE above(id) AS (
            SELECT NEW.parent_id
            UNION
            SELECT folders.parent_id FROM above
            JOIN collection_folders AS folders ON folders.id = above.id
            WHERE folders.parent_id IS NOT NULL
        )
        SELECT id FROM above
    );
END;

CREATE TRIGGER check_new_collection_folder_name
BEFORE INSERT ON collection_folders
WHEN EXISTS (
    SELECT 1 FROM smart_collections
    WHERE ifnull(folder_id, 0) = ifnull(NEW.parent_id, 0) AND canonical_name = NEW.canonical_name
)
BEGIN
    SELECT RAISE(ABORT, 'a smart collection here has this name');
END;

CREATE TRIGGER check_new_smart_collection_name
BEFORE INSERT ON smart_collections
WHEN EXISTS (
    SELECT 1 FROM collection_folders
    WHERE ifnull(parent_id, 0) = ifnull(NEW.folder_id, 0) AND canonical_name = NEW.canonical_name
)
BEGIN
    SELECT RAISE(ABORT, 'a collection folder here has this name');
END;

CREATE TRIGGER check_changed_collection_folder_name
BEFORE UPDATE ON collection_folders
WHEN EXISTS (
    SELECT 1 FROM smart_collections
    WHERE ifnull(folder_id, 0) = ifnull(NEW.parent_id, 0) AND canonical_name = NEW.canonical_name
)
BEGIN
    SELECT RAISE(ABORT, 'a smart collection here has this name');
END;

CREATE TRIGGER check_changed_smart_collection_name
BEFORE UPDATE ON smart_collections
WHEN EXISTS (
    SELECT 1 FROM collection_folders
    WHERE ifnull(parent_id, 0) = ifnull(NEW.folder_id, 0) AND canonical_name = NEW.canonical_name
)
BEGIN
    SELECT RAISE(ABORT, 'a collection folder here has this name');
END;

CREATE INDEX idx_media_items_folder_modified_at
ON media_items (folder_id, modified_at DESC, canonical_name);

CREATE INDEX idx_media_items_shuffle
    ON media_items (folder_id, is_missing, capture_date, color_label, kind, rating);

CREATE TABLE label_names (
    label TEXT NOT NULL PRIMARY KEY
        CHECK (label IN ('red', 'yellow', 'green', 'blue', 'purple')),
    name TEXT NOT NULL CHECK (length(name) BETWEEN 1 AND 50),
    canonical_name TEXT NOT NULL UNIQUE CHECK (
        length(canonical_name) > 0
        AND canonical_name NOT IN ('red', 'yellow', 'green', 'blue', 'purple', 'no label')
    )
) STRICT, WITHOUT ROWID;

CREATE TRIGGER prevent_labeled_folder_delete
BEFORE DELETE ON folders
WHEN OLD.color_label IS NOT NULL
BEGIN
    SELECT RAISE(ABORT, 'a folder with a color label cannot be deleted');
END;

CREATE TRIGGER prevent_annotated_item_delete
BEFORE DELETE ON media_items
WHEN OLD.color_label IS NOT NULL OR OLD.rating <> 0
    OR EXISTS (SELECT 1 FROM media_item_keywords WHERE item_id = OLD.id)
BEGIN
    SELECT RAISE(ABORT, 'a photo with a label, rating or keywords cannot be deleted');
END;

CREATE TRIGGER prevent_present_item_in_missing_folder_insert
BEFORE INSERT ON media_items
WHEN NEW.is_missing = 0
    AND EXISTS (SELECT 1 FROM folders WHERE id = NEW.folder_id AND is_missing = 1)
BEGIN
    SELECT RAISE(ABORT, 'nothing can be present in a missing folder');
END;

CREATE TRIGGER prevent_present_item_in_missing_folder_update
BEFORE UPDATE OF folder_id, is_missing ON media_items
WHEN NEW.is_missing = 0
    AND (OLD.is_missing <> 0 OR NEW.folder_id <> OLD.folder_id)
    AND EXISTS (SELECT 1 FROM folders WHERE id = NEW.folder_id AND is_missing = 1)
BEGIN
    SELECT RAISE(ABORT, 'nothing can be present in a missing folder');
END;

CREATE TRIGGER prevent_present_folder_in_missing_folder_insert
BEFORE INSERT ON folders
WHEN NEW.is_missing = 0
    AND EXISTS (SELECT 1 FROM folders WHERE id = NEW.parent_id AND is_missing = 1)
BEGIN
    SELECT RAISE(ABORT, 'nothing can be present in a missing folder');
END;

CREATE TRIGGER prevent_present_folder_in_missing_folder_update
BEFORE UPDATE OF parent_id, is_missing ON folders
WHEN NEW.is_missing = 0
    AND (OLD.is_missing <> 0 OR NEW.parent_id IS NOT OLD.parent_id)
    AND EXISTS (SELECT 1 FROM folders WHERE id = NEW.parent_id AND is_missing = 1)
BEGIN
    SELECT RAISE(ABORT, 'nothing can be present in a missing folder');
END;

CREATE TRIGGER prevent_missing_folder_with_present_contents
BEFORE UPDATE OF is_missing ON folders
WHEN NEW.is_missing = 1 AND OLD.is_missing = 0
    AND (EXISTS (SELECT 1 FROM media_items WHERE folder_id = NEW.id AND is_missing = 0)
        OR EXISTS (SELECT 1 FROM folders WHERE parent_id = NEW.id AND is_missing = 0))
BEGIN
    SELECT RAISE(ABORT, 'a folder with something present in it cannot be marked missing');
END;

CREATE TRIGGER prevent_missing_folder_with_present_contents_insert
BEFORE INSERT ON folders
WHEN NEW.is_missing = 1
    AND (EXISTS (SELECT 1 FROM media_items WHERE folder_id = NEW.id AND is_missing = 0)
        OR EXISTS (SELECT 1 FROM folders WHERE parent_id = NEW.id AND is_missing = 0))
BEGIN
    SELECT RAISE(ABORT, 'a folder with something present in it cannot be marked missing');
END;

INSERT INTO grdb_migrations (identifier) VALUES ('v1_chosen_folders');

INSERT INTO grdb_migrations (identifier) VALUES ('v2_known_subfolders');

INSERT INTO grdb_migrations (identifier) VALUES ('v3_no_random_keys');

INSERT INTO grdb_migrations (identifier) VALUES ('v4_move_matching');

INSERT INTO grdb_migrations (identifier) VALUES ('v5_one_photo_per_item');

INSERT INTO grdb_migrations (identifier) VALUES ('v6_keywords');

INSERT INTO grdb_migrations (identifier) VALUES ('v7_smart_collections');

INSERT INTO grdb_migrations (identifier) VALUES ('v8_items_to_match');

INSERT INTO grdb_migrations (identifier) VALUES ('v9_collection_folders');

INSERT INTO grdb_migrations (identifier) VALUES ('v10_missing_folder_contents');

INSERT INTO grdb_migrations (identifier) VALUES ('v11_twins');

INSERT INTO grdb_migrations (identifier) VALUES ('v12_sort_by_date_modified');

INSERT INTO grdb_migrations (identifier) VALUES ('v13_ratings');

INSERT INTO grdb_migrations (identifier) VALUES ('v14_label_names');

INSERT INTO grdb_migrations (identifier) VALUES ('v15_folder_times');

INSERT INTO grdb_migrations (identifier) VALUES ('v16_keep_labels');

INSERT INTO grdb_migrations (identifier) VALUES ('v17_keep_keywords_and_missing_folders');
