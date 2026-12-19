"""SQLite job persistence.

Deliberately a narrow, single-table store behind a small class. When this
service moves to Cloudflare Containers the same methods are implemented with D1
and nothing above this layer changes: the job manager only ever talks to this
interface.

The schema keeps the manifest JSON as text so the original request is always
recoverable for a retry or a support investigation.
"""

from __future__ import annotations

import json
import sqlite3
import time
from pathlib import Path
from threading import Lock
from typing import Any

_SCHEMA = """
CREATE TABLE IF NOT EXISTS jobs (
    id                TEXT PRIMARY KEY,
    owner             TEXT NOT NULL,
    status            TEXT NOT NULL,
    phase             TEXT NOT NULL DEFAULT '',
    progress          REAL NOT NULL DEFAULT 0,
    error             TEXT NOT NULL DEFAULT '',
    warnings          TEXT NOT NULL DEFAULT '[]',
    manifest          TEXT NOT NULL,
    output_path       TEXT NOT NULL DEFAULT '',
    width             INTEGER NOT NULL DEFAULT 0,
    height            INTEGER NOT NULL DEFAULT 0,
    fps               INTEGER NOT NULL DEFAULT 0,
    duration_ms       INTEGER NOT NULL DEFAULT 0,
    frames_done       INTEGER NOT NULL DEFAULT 0,
    total_frames      INTEGER NOT NULL DEFAULT 0,
    size_bytes        INTEGER NOT NULL DEFAULT 0,
    elapsed_seconds   REAL NOT NULL DEFAULT 0,
    has_audio         INTEGER NOT NULL DEFAULT 0,
    cancel_requested  INTEGER NOT NULL DEFAULT 0,
    created_at        REAL NOT NULL,
    updated_at        REAL NOT NULL,
    started_at        REAL,
    finished_at       REAL
);
CREATE INDEX IF NOT EXISTS jobs_owner_created
    ON jobs (owner, created_at DESC);
CREATE INDEX IF NOT EXISTS jobs_status
    ON jobs (status);
"""

_ALLOWED_COLUMNS = {
    "status",
    "phase",
    "progress",
    "error",
    "warnings",
    "output_path",
    "width",
    "height",
    "fps",
    "duration_ms",
    "frames_done",
    "total_frames",
    "size_bytes",
    "elapsed_seconds",
    "has_audio",
    "cancel_requested",
    "started_at",
    "finished_at",
}


class JobStore:
    def __init__(self, path: Path):
        self.path = path
        self._lock = Lock()
        with self._connection() as connection:
            connection.executescript(_SCHEMA)

    def _connection(self) -> sqlite3.Connection:
        connection = sqlite3.connect(str(self.path), timeout=30)
        connection.row_factory = sqlite3.Row
        connection.execute("PRAGMA journal_mode=WAL")
        connection.execute("PRAGMA synchronous=NORMAL")
        return connection

    # -- create / read ------------------------------------------------------

    def create(self, job_id: str, owner: str, manifest: dict) -> dict:
        now = time.time()
        with self._lock, self._connection() as connection:
            connection.execute(
                """
                INSERT INTO jobs (id, owner, status, phase, manifest, created_at,
                                  updated_at)
                VALUES (?, ?, 'queued', 'queued', ?, ?, ?)
                """,
                (job_id, owner, json.dumps(manifest), now, now),
            )
        return self.get(job_id) or {}

    def get(self, job_id: str) -> dict | None:
        with self._connection() as connection:
            row = connection.execute(
                "SELECT * FROM jobs WHERE id = ?", (job_id,)
            ).fetchone()
        return _row(row) if row else None

    def owned(self, job_id: str, owner: str) -> dict | None:
        job = self.get(job_id)
        if job is None or job.get("owner") != owner:
            return None
        return job

    def list_owned(self, owner: str, limit: int = 50) -> list[dict]:
        with self._connection() as connection:
            rows = connection.execute(
                "SELECT * FROM jobs WHERE owner = ? ORDER BY created_at DESC LIMIT ?",
                (owner, max(1, min(200, limit))),
            ).fetchall()
        return [_row(row) for row in rows]

    # -- update -------------------------------------------------------------

    def update(self, job_id: str, **fields: Any) -> None:
        cleaned = {key: value for key, value in fields.items() if key in _ALLOWED_COLUMNS}
        if not cleaned:
            return

        if "warnings" in cleaned and not isinstance(cleaned["warnings"], str):
            cleaned["warnings"] = json.dumps(list(cleaned["warnings"]))

        assignments = ", ".join(f"{key} = ?" for key in cleaned)
        values = list(cleaned.values())
        values.append(time.time())
        values.append(job_id)

        with self._lock, self._connection() as connection:
            connection.execute(
                f"UPDATE jobs SET {assignments}, updated_at = ? WHERE id = ?",
                values,
            )

    def request_cancel(self, job_id: str) -> None:
        self.update(job_id, cancel_requested=1)

    # -- housekeeping -------------------------------------------------------

    def stale_finished(self, older_than_seconds: float) -> list[dict]:
        cutoff = time.time() - older_than_seconds
        with self._connection() as connection:
            rows = connection.execute(
                "SELECT * FROM jobs WHERE status IN "
                "('completed', 'failed', 'cancelled') AND updated_at < ?",
                (cutoff,),
            ).fetchall()
        return [_row(row) for row in rows]

    def delete(self, job_id: str) -> None:
        with self._lock, self._connection() as connection:
            connection.execute("DELETE FROM jobs WHERE id = ?", (job_id,))

    def counts(self) -> dict[str, int]:
        with self._connection() as connection:
            rows = connection.execute(
                "SELECT status, COUNT(*) AS total FROM jobs GROUP BY status"
            ).fetchall()
        return {str(row["status"]): int(row["total"]) for row in rows}

    def queued_ids(self) -> list[str]:
        with self._connection() as connection:
            rows = connection.execute(
                "SELECT id FROM jobs WHERE status = 'queued' ORDER BY created_at"
            ).fetchall()
        return [str(row["id"]) for row in rows]


def _row(row: sqlite3.Row) -> dict:
    data = dict(row)
    try:
        data["warnings"] = json.loads(data.get("warnings") or "[]")
    except ValueError:
        data["warnings"] = []
    data["cancel_requested"] = bool(data.get("cancel_requested"))
    data["has_audio"] = bool(data.get("has_audio"))
    if data.get("manifest"):
        try:
            data["manifest"] = json.loads(data["manifest"])
        except ValueError:
            data["manifest"] = {}
    return data
