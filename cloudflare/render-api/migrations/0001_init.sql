-- D1 schema for yokedin-render-api.
-- D1 is the authoritative store for jobs, ownership, download state and
-- cleanup. Large manifests and media live in the separate render R2 bucket.

CREATE TABLE IF NOT EXISTS assets (
    id            TEXT PRIMARY KEY,
    owner_uid     TEXT NOT NULL,
    r2_key        TEXT NOT NULL,
    extension     TEXT NOT NULL,
    content_type  TEXT NOT NULL DEFAULT '',
    original_name TEXT NOT NULL DEFAULT '',
    size_bytes    INTEGER NOT NULL DEFAULT 0,
    created_at    INTEGER NOT NULL
);

CREATE INDEX IF NOT EXISTS assets_owner_created
    ON assets (owner_uid, created_at DESC);

CREATE TABLE IF NOT EXISTS renders (
    id                         TEXT PRIMARY KEY,
    owner_uid                  TEXT NOT NULL,
    status                     TEXT NOT NULL,
    phase                      TEXT NOT NULL DEFAULT '',
    progress                   REAL NOT NULL DEFAULT 0,
    error                      TEXT NOT NULL DEFAULT '',
    warnings                   TEXT NOT NULL DEFAULT '[]',
    kind                       TEXT NOT NULL DEFAULT 'movie',
    title                      TEXT NOT NULL DEFAULT '',
    movie_id                   TEXT NOT NULL DEFAULT '',
    width                      INTEGER NOT NULL DEFAULT 0,
    height                     INTEGER NOT NULL DEFAULT 0,
    fps                        INTEGER NOT NULL DEFAULT 0,
    duration_ms                INTEGER NOT NULL DEFAULT 0,
    frames_done                INTEGER NOT NULL DEFAULT 0,
    total_frames               INTEGER NOT NULL DEFAULT 0,
    size_bytes                 INTEGER NOT NULL DEFAULT 0,
    elapsed_seconds            REAL NOT NULL DEFAULT 0,
    has_audio                  INTEGER NOT NULL DEFAULT 0,
    manifest_key               TEXT NOT NULL DEFAULT '',
    slot                       TEXT NOT NULL DEFAULT '',
    attempt                    INTEGER NOT NULL DEFAULT 0,
    lease_expires_at           INTEGER,
    cancel_requested           INTEGER NOT NULL DEFAULT 0,
    output_key                 TEXT NOT NULL DEFAULT '',
    output_content_type        TEXT NOT NULL DEFAULT 'video/mp4',
    output_size_bytes          INTEGER NOT NULL DEFAULT 0,
    multipart_upload_id        TEXT NOT NULL DEFAULT '',
    upload_started_at          INTEGER,
    created_at                 INTEGER NOT NULL,
    updated_at                 INTEGER NOT NULL,
    started_at                 INTEGER,
    finished_at                INTEGER,
    completed_at               INTEGER,
    expires_at                 INTEGER,
    download_state             TEXT NOT NULL DEFAULT 'none',
    download_lease_expires_at  INTEGER,
    download_confirmed_at      INTEGER,
    deleted_at                 INTEGER,
    deletion_reason            TEXT NOT NULL DEFAULT '',
    deletion_attempts          INTEGER NOT NULL DEFAULT 0,
    last_delete_error          TEXT NOT NULL DEFAULT ''
);

CREATE INDEX IF NOT EXISTS renders_owner_created
    ON renders (owner_uid, created_at DESC);

CREATE INDEX IF NOT EXISTS renders_status
    ON renders (status);

CREATE INDEX IF NOT EXISTS renders_expiry
    ON renders (status, expires_at);

CREATE INDEX IF NOT EXISTS renders_slot_status
    ON renders (slot, status);
