CREATE TABLE grdb_migrations (identifier TEXT NOT NULL PRIMARY KEY);

CREATE TABLE volumes (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    identity_key TEXT NOT NULL COLLATE NOCASE UNIQUE
        CHECK (length(identity_key) > 0),
    kind TEXT NOT NULL CHECK (kind IN ('network', 'local')),
    last_rescan_at INTEGER,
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
    shuffle_seed INTEGER,
    color_label TEXT CHECK (
    color_label IS NULL
    OR color_label IN ('red', 'yellow', 'green', 'blue', 'purple')
),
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
), replaced_size INTEGER
    CHECK (replaced_size IS NULL OR replaced_size >= 0), replaced_hash BLOB
    CHECK (replaced_hash IS NULL OR length(replaced_hash) = 32),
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

CREATE INDEX idx_media_items_shuffle
ON media_items (folder_id, is_missing, capture_date, color_label, kind);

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

CREATE INDEX idx_media_items_replaced
    ON media_items (replaced_size, replaced_hash)
    WHERE replaced_size IS NOT NULL;

CREATE INDEX idx_media_items_provisional
    ON media_items (file_size) WHERE is_provisional = 1;

CREATE TRIGGER media_items_replaced_pair_insert
    BEFORE INSERT ON media_items
    WHEN (NEW.replaced_size IS NULL) <> (NEW.replaced_hash IS NULL)
    BEGIN
        SELECT RAISE(ABORT, 'replaced fingerprint needs size and hash together');
    END;

CREATE TRIGGER media_items_replaced_pair_update
    BEFORE UPDATE OF replaced_size, replaced_hash ON media_items
    WHEN (NEW.replaced_size IS NULL) <> (NEW.replaced_hash IS NULL)
    BEGIN
        SELECT RAISE(ABORT, 'replaced fingerprint needs size and hash together');
    END;

INSERT INTO grdb_migrations (identifier) VALUES ('v1_chosen_folders');

INSERT INTO grdb_migrations (identifier) VALUES ('v2_known_subfolders');

INSERT INTO grdb_migrations (identifier) VALUES ('v3_no_random_keys');

INSERT INTO grdb_migrations (identifier) VALUES ('v4_move_matching');
